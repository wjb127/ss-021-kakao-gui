import XCTest
@testable import InboxMobile

final class RoomFilterTests: XCTestCase {
    private func room(_ id: String, _ category: String?, unread: Int = 0, at: String? = nil,
                      preview: String? = nil, stage: String? = nil, name: String = "가") -> Room {
        Room(id: id, display_name: name, category: category, member_count: 2, unread_count: unread,
             last_message_at: at, last_message_preview: preview,
             board: stage.map { Board(stage: $0, revision: 1, position: nil) })
    }

    func testCategoryChannelAndSortMatchDesk() {
        let rooms = [
            room("1", "client", at: "2026-12-13T09:00:00Z"),
            room("manual_sms_2", "client", at: "2026-12-13T10:00:00Z"),
            room("3", "casual", at: "2026-12-13T11:00:00Z"),
            room("4", "client", at: nil),
        ]
        var o = RoomFilterOptions()
        XCTAssertEqual(o.apply(rooms).map(\.id), ["manual_sms_2", "1", "4"])
        o.channel = .kakao
        XCTAssertEqual(o.apply(rooms).map(\.id), ["1", "4"])
        o.category = .casual
        o.channel = .all
        XCTAssertEqual(o.apply(rooms).map(\.id), ["3"])
        o.category = .all
        XCTAssertEqual(o.apply(rooms).map(\.id), ["3", "manual_sms_2", "1", "4"])
    }

    func testQueryMatchesNameOrPreview() {
        let rooms = [room("1", nil, preview: "다라", name: "가나"), room("2", nil, preview: "마", name: "바")]
        var o = RoomFilterOptions(category: .all)
        o.query = "라"
        XCTAssertEqual(o.apply(rooms).map(\.id), ["1"])
        o.query = "바"
        XCTAssertEqual(o.apply(rooms).map(\.id), ["2"])
    }

    func testUnreadAndStageFilters() {
        let rooms = [room("1", nil, unread: 2, stage: "payment"), room("2", nil, unread: 0, stage: "payment"), room("3", nil, unread: 5)]
        var o = RoomFilterOptions(category: .all)
        o.unreadOnly = true
        XCTAssertEqual(Set(o.apply(rooms).map(\.id)), ["1", "3"])
        o.stage = .payment
        XCTAssertEqual(o.apply(rooms).map(\.id), ["1"])
        o.unreadOnly = false
        o.stage = .new
        XCTAssertEqual(o.apply(rooms).map(\.id), ["3"], "보드 정보가 없으면 응대필요로 본다")
    }

    func testUnreadCountsAndBadgeText() {
        let rooms = [room("1", "client", unread: 3), room("manual_sms_2", "client", unread: 1), room("3", "casual", unread: 7)]
        let o = RoomFilterOptions()
        XCTAssertEqual(o.unreadRooms(rooms, channel: .all), 2)
        XCTAssertEqual(o.unreadRooms(rooms, channel: .sms), 1)
        XCTAssertEqual(RoomFilterOptions.totalUnread(rooms, admin: true), 4)
        XCTAssertEqual(RoomFilterOptions.totalUnread(rooms, admin: false), 11)
        XCTAssertEqual(RoomFilterOptions.unreadText(99), "99")
        XCTAssertEqual(RoomFilterOptions.unreadText(100), "99+")
    }
}

final class RoomSnapshotTests: XCTestCase {
    func testSnapshotComparesByTokenNotRoomIds() {
        let a = Room(id: "1", display_name: "가", category: nil, member_count: 1, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        let b = Room(id: "1", display_name: "가", category: nil, member_count: 1, unread_count: 9, last_message_at: nil, last_message_preview: nil)
        XCTAssertEqual([a], [b], "Room 은 id 로만 같다")
        XCTAssertNotEqual(RoomSnapshot(token: 1, rooms: [a]), RoomSnapshot(token: 2, rooms: [b]))
    }
}
