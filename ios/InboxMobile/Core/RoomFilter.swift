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

/// 방 목록에서 한 번만 계산해 두는 값 (rooms 가 바뀔 때마다 MobileStore 가 새로 만든다).
/// 탭 배지·보드·채널 라벨·검색 화면이 body 마다 전체 목록을 거르고 정렬하지 않게 한다
struct RoomSummary {
    /// 인박스 탭 배지 수 (관리자는 고객 방, 아니면 모든 방의 안 읽음 합. 데스크 totalClientUnread)
    let totalUnread: Int
    /// 보드에 올라가는 방, 보드 순서 (관리자는 고객 방만)
    let boardRooms: [Room]
    /// 단계별 보드 카드 (보드 순서 유지)
    let boardColumns: [Stage: [Room]]
    /// id → 방
    let byID: [String: Room]
    /// 고객·잡담 구분 → 채널 → 안 읽은 방 수 (채널 라벨 숫자)
    private let unreadRoomCounts: [RoomCategoryFilter: [MessageChannel: Int]]

    init(_ rooms: [Room], admin: Bool) {
        totalUnread = RoomFilterOptions.totalUnread(rooms, admin: admin)
        let board = BoardOrder.boardRooms(rooms, admin: admin)
        boardRooms = board
        boardColumns = Dictionary(grouping: board, by: \.stageEnum)
        // 같은 id 가 두 번 오면 앞의 것을 쓴다 (목록 탐색 first(where:) 와 같음)
        byID = Dictionary(rooms.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var counts: [RoomCategoryFilter: [MessageChannel: Int]] = [:]
        for room in rooms where room.unread_count > 0 {
            var categories: [RoomCategoryFilter] = [.all]
            if room.category == "client" { categories.append(.client) }
            if room.category == "casual" { categories.append(.casual) }
            for category in categories {
                counts[category, default: [:]][.all, default: 0] += 1
                counts[category, default: [:]][room.channel, default: 0] += 1
            }
        }
        unreadRoomCounts = counts
    }

    func column(_ stage: Stage) -> [Room] { boardColumns[stage] ?? [] }

    /// RoomFilterOptions.unreadRooms 와 같은 수
    func unreadRooms(category: RoomCategoryFilter, channel: MessageChannel) -> Int {
        unreadRoomCounts[category]?[channel] ?? 0
    }
}
