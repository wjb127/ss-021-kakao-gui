import Foundation
import ImageIO

// 인박스 수집기: macOS 알림 DB 를 3초마다 읽어 크몽·숨고·카톡 알림을 수집기 전용 DB 에 쌓는다.
// 메시지 앱 DB(아이폰 문자 전달)는 30초마다 읽어 문자(SMS·RCS)를 쌓는다.
// LaunchAgent(com.kakao-gui.collector) 로 상주한다.
// ★ 알림 제목·본문은 표준 출력·오류에 절대 찍지 않는다 (LaunchAgent 로그 파일에 고객 내용이 남는다)

// 새로 만드는 DB·저널 파일은 소유자만 읽고 쓰게 (600)
umask(0o077)

let pollInterval: TimeInterval = 3
let pruneInterval: Double = 86_400
let smsInterval: Double = 30
/// 문자 첫 실행 때 채우는 기간 (고객 번호로 지정하면 지난 대화가 바로 보이게)
let smsBackfillDays: Double = 30
/// 연락처 이름 표를 다시 읽는 주기
let contactsInterval: Double = 600
let version = "3"

func log(_ message: String) {
    FileHandle.standardError.write(Data("[inbox-collector] \(message)\n".utf8))
}

final class Collector {
    let store: CollectorStore
    let source: NotificationSource
    let smsSource: MessagesSource
    private var contacts: [String: String] = [:]
    private var contactsLoadedAt: Double = 0

    init(store: CollectorStore, source: NotificationSource = NotificationSource(), smsSource: MessagesSource = MessagesSource()) {
        self.store = store
        self.source = source
        self.smsSource = smsSource
    }

    /// 문자 한 번 읽기. 돌려주는 값은 저장 건수 (내용 없음). 오류는 meta sms_error 에 남긴다
    @discardableResult
    func pollSms(now: Double = Date().timeIntervalSince1970) -> Int {
        do {
            let maxRow = try smsSource.maxRowId()
            var cursor: Int64
            if let last = store.meta("sms_last_rowid").flatMap(Int64.init) {
                // 메시지 DB 를 새로 만들면 번호가 줄어든다 → 처음부터 (중복은 guid 가 막는다)
                cursor = maxRow < last ? 0 : last
            } else {
                cursor = try smsSource.rowIdBefore(unixSeconds: now - smsBackfillDays * 86_400)
            }
            if now - contactsLoadedAt > contactsInterval {
                contacts = ContactBook.load()
                contactsLoadedAt = now
            }
            var saved = 0
            while true {
                let records = try smsSource.records(after: cursor)
                let full = records.count >= MessagesSource.batchLimit
                let next = full ? (records.last?.rowId ?? cursor) : max(cursor, maxRow)
                try store.saveSms(records, names: contacts, cursor: next, now: now)
                saved += records.count
                cursor = next
                if !full { break }
            }
            copySmsAttachments(now: now)
            store.setMeta("sms_error", "")
            return saved
        } catch {
            store.setMeta("sms_error", String(describing: error))
            return -1
        }
    }

    /// 문자 첨부 원본을 인박스가 읽을 수 있는 곳(~/.kakaocli/sms-attachments/<guid>/)으로 복사한다.
    /// 인박스 서버는 전체 디스크 접근 권한이 없어 메시지 앱 폴더를 직접 못 읽는다.
    /// 아직 안 받아진 파일이 있으면 하루 동안은 다음 주기에 다시 시도하고, 그 뒤엔 있는 것만 남긴다
    func copySmsAttachments(now: Double) {
        let root = NSHomeDirectory() + "/.kakaocli/sms-attachments"
        let fm = FileManager.default
        for item in store.smsPendingAttachments(limit: 50) {
            guard let files = try? smsSource.attachments(messageRowId: item.rowId) else { continue }
            let ready = files.filter { fm.fileExists(atPath: $0.path) }
            if ready.count < files.count && now - item.at < 86_400 { continue }
            let safe = item.guid.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
            let dir = "\(root)/\(safe)"
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            var saved: [[String: Any]] = []
            for (index, file) in ready.enumerated() {
                var name = (file.name as NSString).lastPathComponent
                    .replacingOccurrences(of: "[/:]", with: "_", options: .regularExpression)
                if name.isEmpty || name.hasPrefix(".") { name = "file\(index)" }
                var mime = file.mime
                var dest = "\(dir)/\(index)_\(name)"
                try? fm.removeItem(atPath: dest)
                // 아이폰 사진(HEIC)은 브라우저·미리보기가 못 여는 곳이 있어 JPEG 로 바꿔 둔다
                if mime == "image/heic" || name.lowercased().hasSuffix(".heic") {
                    let jpeg = (dest as NSString).deletingPathExtension + ".jpg"
                    if Self.convertToJPEG(from: file.path, to: jpeg) {
                        dest = jpeg
                        mime = "image/jpeg"
                    } else {
                        try? fm.copyItem(atPath: file.path, toPath: dest)
                    }
                } else {
                    do { try fm.copyItem(atPath: file.path, toPath: dest) } catch { continue }
                }
                let size = (try? fm.attributesOfItem(atPath: dest)[.size] as? Int) ?? 0
                saved.append(["path": dest, "name": (dest as NSString).lastPathComponent, "mime": mime, "size": size])
            }
            guard let data = try? JSONSerialization.data(withJSONObject: saved),
                  let json = String(data: data, encoding: .utf8) else { continue }
            try? store.saveSmsAttachments(guid: item.guid, filesJSON: json, now: now)
        }
    }

    static func convertToJPEG(from source: String, to dest: String) -> Bool {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: source) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dest) as CFURL, "public.jpeg" as CFString, 1, nil)
        else { return false }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil)
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let orientation = (props as? [CFString: Any])?[kCGImagePropertyOrientation] {
            options[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(out, image, options as CFDictionary)
        return CGImageDestinationFinalize(out)
    }

    /// 한 번 읽는다. 돌려주는 값은 채널별 저장 건수 (내용 없음)
    @discardableResult
    func pollOnce(now: Double = Date().timeIntervalSince1970) -> [String: Int] {
        var counts: [String: Int] = [:]
        do {
            let maxId = try source.maxRecordId()
            guard let last = store.meta("last_rec_id").flatMap(Int64.init) else {
                // 첫 실행은 지금부터 받는다. 지난 알림을 쏟아내지 않는다
                try store.save(events: [], cursor: maxId, now: now)
                store.setMeta("source_error", "")
                counts["baseline"] = 1
                return counts
            }
            // 알림 DB 가 초기화되면 번호가 줄어든다. 이때 남아 있는 기록은 전부 초기화 뒤에 온
            // 새 알림이므로 처음(0)부터 다시 읽는다. maxId 로 맞추면 초기화 뒤 첫 읽기 전까지
            // 온 알림을 통째로 건너뛴다. 중복은 가져오기 쪽 (rec_id, 받은 시각) 판정이 막는다
            if maxId < last { log("알림 DB 번호가 줄어 처음부터 다시 읽음 (\(last) → 0)") }
            var cursor = maxId < last ? 0 : last
            var events: [CollectorEvent] = []
            for record in try source.records(after: cursor, apps: Classifier.watchedApps) {
                if let event = Classifier.classify(record) {
                    events.append(event)
                    counts[event.channel.rawValue, default: 0] += 1
                } else {
                    counts["skipped", default: 0] += 1
                }
                cursor = max(cursor, record.recId)
            }
            try store.save(events: events, cursor: max(cursor, maxId), now: now)
            store.setMeta("source_error", "")
        } catch {
            // 오류 문구는 SQLite 메시지라 고객 내용이 없다
            store.setMeta("source_error", String(describing: error))
            counts["error"] = 1
        }
        return counts
    }

    func run() -> Never {
        store.setMeta("started_at", String(Date().timeIntervalSince1970))
        store.setMeta("version", version)
        var lastPrune: Double = 0
        var lastSms: Double = 0
        var lastError = ""
        var lastSmsError = ""
        while true {
            let now = Date().timeIntervalSince1970
            pollOnce(now: now)
            store.setMeta("heartbeat", String(now))
            // 오류 상태가 바뀔 때만 로그 한 줄 (3초마다 같은 줄이 쌓이지 않게)
            let currentError = store.meta("source_error") ?? ""
            if currentError != lastError {
                log(currentError.isEmpty ? "알림 DB 읽기 정상" : "알림 DB 읽기 실패: \(currentError)")
                lastError = currentError
            }
            if now - lastSms >= smsInterval {
                pollSms(now: now)
                lastSms = now
                let currentSmsError = store.meta("sms_error") ?? ""
                if currentSmsError != lastSmsError {
                    log(currentSmsError.isEmpty ? "문자 DB 읽기 정상" : "문자 DB 읽기 실패: \(currentSmsError)")
                    lastSmsError = currentSmsError
                }
            }
            if now - lastPrune > pruneInterval {
                store.prune(now: now)
                lastPrune = now
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }
}

let arguments = Set(CommandLine.arguments.dropFirst())

if arguments.contains("--version") {
    print("inbox-collector \(version)")
    exit(0)
}

let store: CollectorStore
do {
    store = try CollectorStore()
} catch {
    log("수집기 DB 열기 실패: \(error)")
    exit(1)
}

if arguments.contains("--once") {
    // 점검용 1회 실행. 건수와 오류만 출력한다
    let collector = Collector(store: store)
    let counts = collector.pollOnce()
    let sms = collector.pollSms()
    let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    print("poll: \(summary.isEmpty ? "new=0" : summary)")
    print("events_total: \(store.eventCount())")
    print("sms_new: \(sms < 0 ? "오류" : String(sms)) sms_total: \(store.smsCount())")
    let smsError = store.meta("sms_error") ?? ""
    print("sms_error: \(smsError.isEmpty ? "(없음)" : smsError)")
    print("last_rec_id: \(store.meta("last_rec_id") ?? "-")")
    let sourceError = store.meta("source_error") ?? ""
    print("source_error: \(sourceError.isEmpty ? "(없음)" : sourceError)")
    exit(0)
}

log("시작 (db: \(store.path))")
Collector(store: store).run()
