import Foundation

// 인박스 수집기: macOS 알림 DB 를 3초마다 읽어 크몽·숨고·카톡 알림을 수집기 전용 DB 에 쌓는다.
// LaunchAgent(com.kakao-gui.collector) 로 상주한다.
// ★ 알림 제목·본문은 표준 출력·오류에 절대 찍지 않는다 (LaunchAgent 로그 파일에 고객 내용이 남는다)

// 새로 만드는 DB·저널 파일은 소유자만 읽고 쓰게 (600)
umask(0o077)

let pollInterval: TimeInterval = 3
let pruneInterval: Double = 86_400
let version = "1"

func log(_ message: String) {
    FileHandle.standardError.write(Data("[inbox-collector] \(message)\n".utf8))
}

final class Collector {
    let store: CollectorStore
    let source: NotificationSource

    init(store: CollectorStore, source: NotificationSource = NotificationSource()) {
        self.store = store
        self.source = source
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
        var lastError = ""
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
    let counts = Collector(store: store).pollOnce()
    let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    print("poll: \(summary.isEmpty ? "new=0" : summary)")
    print("events_total: \(store.eventCount())")
    print("last_rec_id: \(store.meta("last_rec_id") ?? "-")")
    let sourceError = store.meta("source_error") ?? ""
    print("source_error: \(sourceError.isEmpty ? "(없음)" : sourceError)")
    exit(0)
}

log("시작 (db: \(store.path))")
Collector(store: store).run()
