import Foundation

/// 수집기 전용 DB (~/.kakaocli/collector.db).
/// 수집기만 쓰고, 인박스 서버(Node)는 읽기 전용으로 연다. kakao-gui.db 에는 쓰지 않는다.
///
/// 계약 (인박스 서버가 이 형식을 읽는다):
/// - events: id 자동 증가 = 가져오기 커서. rec_id 는 알림 DB 초기화 때 다시 작아질 수 있어 커서로 쓰지 않는다
///   at·collected_at 은 유닉스 초(REAL). actionable 1/0. chat_id 는 카톡만
/// - meta: last_rec_id(알림 DB 커서), heartbeat(유닉스 초), source_error(빈 문자열 = 정상), started_at
/// - 저널 모드 DELETE (읽기 전용 연결이 -shm 없이 열리게)
final class CollectorStore {
    /// 잡담방 카톡 본문도 일단 저장되므로 오래 두지 않는다. 인박스 서버는 30초 안에 가져간다
    static let retentionDays: Double = 7

    static var defaultPath: String {
        if let override = ProcessInfo.processInfo.environment["INBOX_COLLECTOR_DB"], !override.isEmpty {
            return override
        }
        return NSHomeDirectory() + "/.kakaocli/collector.db"
    }

    let path: String
    private let db: SQLiteDB

    init(path: String = CollectorStore.defaultPath) throws {
        self.path = path
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        db = try SQLiteDB(path: path)
        // umask 077 로 새 파일은 600 으로 생긴다. 예전에 다른 권한으로 생긴 파일도 600 으로 맞춘다
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        try migrate()
    }

    private func migrate() throws {
        try db.execScript(
            """
            PRAGMA journal_mode = DELETE;
            CREATE TABLE IF NOT EXISTS events (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              rec_id INTEGER NOT NULL,
              app_id TEXT NOT NULL,
              channel TEXT NOT NULL,
              title TEXT NOT NULL,
              body TEXT NOT NULL,
              at REAL NOT NULL,
              chat_id TEXT,
              actionable INTEGER NOT NULL,
              collected_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_events_collected ON events(collected_at);
            CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            """
        )
    }

    func meta(_ key: String) -> String? {
        (try? db.rows("SELECT value FROM meta WHERE key = ?", [key]))?.first?["value"] as? String
    }

    func setMeta(_ key: String, _ value: String) {
        _ = try? db.run("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
    }

    /// 이벤트 저장과 커서 이동을 한 트랜잭션으로 한다. 중간에 죽어도 같은 알림이 두 번 들어가지 않는다
    func save(events: [CollectorEvent], cursor: Int64, now: Double) throws {
        try db.transaction {
            for event in events {
                try db.run(
                    """
                    INSERT INTO events(rec_id, app_id, channel, title, body, at, chat_id, actionable, collected_at)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [event.recId, event.appId, event.channel.rawValue, event.title, event.body,
                     event.at, event.chatId, event.actionable ? 1 : 0, now]
                )
            }
            try db.run(
                "INSERT INTO meta(key, value) VALUES('last_rec_id', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [String(cursor)]
            )
        }
    }

    func prune(now: Double) {
        _ = try? db.run("DELETE FROM events WHERE collected_at < ?", [now - Self.retentionDays * 86_400])
    }

    func eventCount() -> Int64 {
        ((try? db.rows("SELECT COUNT(*) AS n FROM events"))?.first?["n"] as? Int64) ?? 0
    }
}
