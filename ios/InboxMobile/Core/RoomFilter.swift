import Foundation

/// 고객/잡담/전체 탭 (데스크 RoomCategoryFilter)
enum RoomCategoryFilter: String, CaseIterable, Identifiable {
    case all = "전체"
    case client = "고객"
    case casual = "잡담"
    var id: String { rawValue }
}

/// 방 목록 조건. 데스크 RoomListView.computeFilteredRooms 와 같은 규칙
struct RoomFilterOptions: Equatable {
    var category: RoomCategoryFilter = .client
    var channel: MessageChannel = .all
    var query = ""
    var stage: Stage?
    var unreadOnly = false

    func matches(_ room: Room) -> Bool {
        if category == .client && room.category != "client" { return false }
        if category == .casual && room.category != "casual" { return false }
        if channel != .all && room.channel != channel { return false }
        if !query.isEmpty && !room.name.localizedCaseInsensitiveContains(query) &&
            !(room.last_message_preview ?? "").localizedCaseInsensitiveContains(query) {
            return false
        }
        if unreadOnly && room.unread_count <= 0 { return false }
        if let stage, room.stageEnum != stage { return false }
        return true
    }

    /// 서버는 카톡 방 뒤에 문자·수동 방을 붙여 보낸다 → 최근 메시지 순으로 섞어 정렬
    func apply(_ rooms: [Room]) -> [Room] {
        rooms.filter(matches).sorted { ($0.last_message_at ?? "") > ($1.last_message_at ?? "") }
    }

    /// 지금 고른 고객·잡담 구분 안에서 이 채널의 안 읽은 방 수
    func unreadRooms(_ rooms: [Room], channel ch: MessageChannel) -> Int {
        rooms.filter { room in
            if category == .client && room.category != "client" { return false }
            if category == .casual && room.category != "casual" { return false }
            if ch != .all && room.channel != ch { return false }
            return room.unread_count > 0
        }.count
    }

    /// 인박스 탭 배지 수: 관리자는 고객 방, 아니면 모든 방의 안 읽음 합 (데스크 totalClientUnread)
    static func totalUnread(_ rooms: [Room], admin: Bool) -> Int {
        let base = admin ? rooms.filter { $0.category == "client" } : rooms
        return base.reduce(0) { $0 + max(0, $1.unread_count) }
    }

    /// 안 읽음 캡슐 글자 (99 넘으면 99+)
    static func unreadText(_ n: Int) -> String { n > 99 ? "99+" : String(n) }
}
