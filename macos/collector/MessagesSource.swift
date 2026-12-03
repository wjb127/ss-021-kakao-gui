import Foundation

/// 메시지 앱 DB 한 건 (아이폰 문자 전달로 맥에 들어온 SMS·RCS)
struct SmsRecord {
    let rowId: Int64
    let guid: String
    let service: String
    /// 대화 식별자. 1:1 이면 전화번호, 단체 문자면 chatNNN
    let chatKey: String
    /// 보낸 사람 번호 (내가 보낸 건 빈 문자열)
    let handle: String
    let text: String
    let isFromMe: Bool
    let hasAttachment: Bool
    /// 유닉스 초
    let at: Double
}

/// ~/Library/Messages/chat.db 를 읽기 전용으로 읽는다. 전체 디스크 접근 권한이 없으면 throw 한다
final class MessagesSource {
    static var defaultPath: String {
        if let override = ProcessInfo.processInfo.environment["INBOX_MESSAGES_DB"], !override.isEmpty {
            return override
        }
        return NSHomeDirectory() + "/Library/Messages/chat.db"
    }

    private static let cocoaEpochOffset: Double = 978_307_200
    /// 한 번에 읽는 최대 건수 (밀린 건 다음 주기에 이어서)
    static let batchLimit = 2000
    private let path: String

    init(path: String = MessagesSource.defaultPath) {
        self.path = path
    }

    func maxRowId() throws -> Int64 {
        let db = try SQLiteDB(path: path, readOnly: true)
        let rows = try db.rows("SELECT COALESCE(MAX(ROWID), 0) AS m FROM message")
        return rows.first?["m"] as? Int64 ?? 0
    }

    /// 이 시각(유닉스 초) 이후 첫 메시지 바로 앞 번호. 첫 실행 때 최근 며칠치만 채우는 데 쓴다
    func rowIdBefore(unixSeconds: Double) throws -> Int64 {
        let db = try SQLiteDB(path: path, readOnly: true)
        let cocoaNanos = Int64((unixSeconds - Self.cocoaEpochOffset) * 1_000_000_000)
        let rows = try db.rows("SELECT MIN(ROWID) AS m FROM message WHERE date >= ?", [cocoaNanos])
        guard let first = rows.first?["m"] as? Int64 else { return try maxRowId() }
        return max(0, first - 1)
    }

    /// 커서 뒤 SMS·RCS 를 읽는다. 반응(좋아요 등)·단체방 이벤트는 뺀다
    func records(after rowId: Int64) throws -> [SmsRecord] {
        let db = try SQLiteDB(path: path, readOnly: true)
        let rows = try db.rows(
            """
            SELECT m.ROWID AS rowid, m.guid AS guid, m.service AS service, m.text AS text,
                   m.attributedBody AS body, m.is_from_me AS from_me, m.date AS date,
                   m.cache_has_attachments AS att, c.chat_identifier AS chat, h.id AS handle
            FROM message m
            JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
            JOIN chat c ON c.ROWID = cmj.chat_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.ROWID > ? AND m.service IN ('SMS', 'RCS')
              AND m.item_type = 0 AND m.associated_message_type = 0
            ORDER BY m.ROWID
            LIMIT ?
            """,
            [rowId, Self.batchLimit]
        )
        return rows.compactMap(Self.decode)
    }

    /// 문자 한 건의 첨부 파일 (메시지 앱이 받아 둔 원본 경로)
    struct AttachmentFile {
        let path: String
        let name: String
        let mime: String
    }

    /// 메시지 ROWID 의 첨부 목록. 파일이 아직 안 받아졌으면 path 가 비어 있지 않아도 파일이 없을 수 있다
    func attachments(messageRowId: Int64) throws -> [AttachmentFile] {
        let db = try SQLiteDB(path: path, readOnly: true)
        let rows = try db.rows(
            """
            SELECT a.filename AS filename, a.transfer_name AS name, a.mime_type AS mime, a.uti AS uti
            FROM message_attachment_join j JOIN attachment a ON a.ROWID = j.attachment_id
            WHERE j.message_id = ? ORDER BY a.ROWID
            """,
            [messageRowId]
        )
        return rows.compactMap { row in
            guard let raw = row["filename"] as? String, !raw.isEmpty else { return nil }
            let full = raw.hasPrefix("~") ? NSHomeDirectory() + raw.dropFirst() : raw
            let name = (row["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? URL(fileURLWithPath: full).lastPathComponent
            var mime = row["mime"] as? String ?? ""
            if mime.isEmpty, (row["uti"] as? String ?? "").contains("heic") { mime = "image/heic" }
            return AttachmentFile(path: full, name: name, mime: mime)
        }
    }

    static func decode(_ row: [String: Any]) -> SmsRecord? {
        guard let rowId = row["rowid"] as? Int64,
              let guid = row["guid"] as? String,
              let chat = row["chat"] as? String, !chat.isEmpty
        else { return nil }
        var text = (row["text"] as? String) ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let body = row["body"] as? Data {
            text = decodeAttributedBody(body) ?? ""
        }
        // 첨부 자리표시 문자(U+FFFC)는 지운다
        text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAttachment = (row["att"] as? Int64 ?? 0) == 1
        if text.isEmpty && !hasAttachment { return nil }
        let raw = Double(row["date"] as? Int64 ?? 0)
        // 옛 기록은 초, 요즘 기록은 나노초 단위다
        let cocoaSeconds = raw > 1_000_000_000_000 ? raw / 1_000_000_000 : raw
        return SmsRecord(
            rowId: rowId,
            guid: guid,
            service: row["service"] as? String ?? "SMS",
            chatKey: chat,
            handle: row["handle"] as? String ?? "",
            text: text,
            isFromMe: (row["from_me"] as? Int64 ?? 0) == 1,
            hasAttachment: hasAttachment,
            at: cocoaSeconds > 0 ? cocoaSeconds + cocoaEpochOffset : Date().timeIntervalSince1970
        )
    }

    /// text 칸이 비고 attributedBody(typedstream)에만 본문이 있는 경우 (RCS 에서 흔함)
    static func decodeAttributedBody(_ data: Data) -> String? {
        if let attributed = (try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: data)) ?? nil {
            return attributed.string
        }
        if let legacy = legacyUnarchive(data) { return legacy }
        return scanTypedStream(data)
    }

    @available(macOS, deprecated: 10.13)
    private static func legacyUnarchiveImpl(_ data: Data) -> String? {
        (NSUnarchiver.unarchiveObject(with: data) as? NSAttributedString)?.string
    }

    private static func legacyUnarchive(_ data: Data) -> String? {
        legacyUnarchiveImpl(data)
    }

    /// NSUnarchiver 가 실패할 때의 보조 해석: "NSString" 뒤 '+' 표식 다음 길이·본문을 읽는다
    static func scanTypedStream(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard let start = bytes.firstRange(of: marker)?.upperBound else { return nil }
        var index = start
        while index < bytes.count && bytes[index] != 0x2B { index += 1 }
        index += 1
        guard index < bytes.count else { return nil }
        var length = Int(bytes[index])
        index += 1
        if length == 0x81 {
            guard index + 1 < bytes.count else { return nil }
            length = Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
            index += 2
        } else if length == 0x82 {
            guard index + 3 < bytes.count else { return nil }
            length = Int(bytes[index]) | (Int(bytes[index + 1]) << 8) | (Int(bytes[index + 2]) << 16) | (Int(bytes[index + 3]) << 24)
            index += 4
        }
        guard length > 0, index + length <= bytes.count else { return nil }
        return String(bytes: bytes[index..<(index + length)], encoding: .utf8)
    }
}

/// 맥 연락처 DB 에서 번호 → 이름 표를 만든다. 실패하면 빈 표 (이름 대신 번호가 보인다)
enum ContactBook {
    static func load() -> [String: String] {
        let base = NSHomeDirectory() + "/Library/Application Support/AddressBook"
        var files = [base + "/AddressBook-v22.abcddb"]
        if let sources = try? FileManager.default.contentsOfDirectory(atPath: base + "/Sources") {
            files += sources.map { "\(base)/Sources/\($0)/AddressBook-v22.abcddb" }
        }
        var names: [String: String] = [:]
        for file in files where FileManager.default.fileExists(atPath: file) {
            guard let db = try? SQLiteDB(path: file, readOnly: true),
                  let rows = try? db.rows(
                    """
                    SELECT r.ZLASTNAME AS last, r.ZFIRSTNAME AS first, r.ZORGANIZATION AS org, p.ZFULLNUMBER AS number
                    FROM ZABCDPHONENUMBER p JOIN ZABCDRECORD r ON r.Z_PK = p.ZOWNER
                    """
                  )
            else { continue }
            for row in rows {
                guard let number = row["number"] as? String else { continue }
                let key = normalize(number)
                guard !key.isEmpty, names[key] == nil else { continue }
                let person = ((row["last"] as? String ?? "") + (row["first"] as? String ?? ""))
                    .trimmingCharacters(in: .whitespaces)
                let name = person.isEmpty ? (row["org"] as? String ?? "") : person
                if !name.isEmpty { names[key] = name }
            }
        }
        return names
    }

    /// 숫자만 남기고 +82 국가번호는 0 으로 바꾼다 (Node 쪽 normalizeSmsKey 와 같은 규칙)
    static func normalize(_ number: String) -> String {
        let digits = number.filter(\.isASCII).filter(\.isNumber)
        if digits.hasPrefix("82") && digits.count >= 11 {
            return "0" + digits.dropFirst(2)
        }
        return digits
    }
}
