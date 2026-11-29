import Foundation

/// macOS 알림 DB 한 건을 복호화한 값
struct NotificationRecord {
    let recId: Int64
    let appId: String
    let title: String
    let subtitle: String
    let body: String
    let identifier: String
    /// 유닉스 초
    let at: Double
}

/// macOS 알림 DB 를 읽기 전용으로 읽는다. 전체 디스크 접근 권한이 없으면 throw 한다 (레이더 NotificationSource 이식)
final class NotificationSource {
    static var defaultPath: String {
        NSHomeDirectory() + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
    }

    /// Cocoa 기준일(2001-01-01)과 유닉스 기준일의 차이
    private static let cocoaEpochOffset: Double = 978_307_200
    private let path: String

    init(path: String = NotificationSource.defaultPath) {
        self.path = path
    }

    func maxRecordId() throws -> Int64 {
        let db = try SQLiteDB(path: path, readOnly: true)
        let rows = try db.rows("SELECT COALESCE(MAX(rec_id), 0) AS m FROM record")
        return rows.first?["m"] as? Int64 ?? 0
    }

    func records(after recId: Int64, apps: [String]) throws -> [NotificationRecord] {
        let db = try SQLiteDB(path: path, readOnly: true)
        let marks = apps.map { _ in "?" }.joined(separator: ",")
        let rows = try db.rows(
            """
            SELECT r.rec_id AS rec_id, a.identifier AS app, r.data AS data, r.delivered_date AS delivered
            FROM record r JOIN app a ON a.app_id = r.app_id
            WHERE r.rec_id > ? AND a.identifier IN (\(marks))
            ORDER BY r.rec_id
            """,
            [recId] + apps.map { $0 as Any? }
        )
        return rows.compactMap(Self.decode)
    }

    static func decode(_ row: [String: Any]) -> NotificationRecord? {
        guard let recId = row["rec_id"] as? Int64,
              let appId = row["app"] as? String,
              let data = row["data"] as? Data,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let request = plist["req"] as? [String: Any]
        else { return nil }
        let cocoa = (row["delivered"] as? Double) ?? (plist["date"] as? Double) ?? 0
        return NotificationRecord(
            recId: recId,
            appId: appId,
            title: request["titl"] as? String ?? "",
            subtitle: request["subt"] as? String ?? "",
            body: request["body"] as? String ?? "",
            identifier: request["iden"] as? String ?? "",
            at: cocoa > 0 ? cocoa + cocoaEpochOffset : Date().timeIntervalSince1970
        )
    }
}
