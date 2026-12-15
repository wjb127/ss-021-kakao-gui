import XCTest
@testable import InboxMobile

final class ChatLayoutTests: XCTestCase {
    private func e(_ id: String, me: Bool, sender: String, _ ts: String) -> Entry {
        Entry(id: id, sender_id: sender, sender_name: sender, text: "가", is_from_me: me, timestamp: ts, type: "text")
    }

    func testSameSenderSameMinuteGroups() {
        let rows = ChatLayout.rows([
            e("1", me: false, sender: "가", "2026-12-13T09:52:01Z"),
            e("2", me: false, sender: "가", "2026-12-13T09:52:30Z"),
            e("3", me: false, sender: "가", "2026-12-13T09:52:50Z"),
        ])
        XCTAssertEqual(rows.map(\.showSender), [true, false, false])
        XCTAssertEqual(rows.map(\.showTime), [false, false, true])
        XCTAssertEqual(rows.map(\.showDate), [true, false, false])
    }

    func testSenderOrMinuteChangeBreaksGroup() {
        let rows = ChatLayout.rows([
            e("1", me: false, sender: "가", "2026-12-13T09:52:01Z"),
            e("2", me: true, sender: "나", "2026-12-13T09:52:10Z"),
            e("3", me: true, sender: "나", "2026-12-13T09:54:00Z"),
        ])
        XCTAssertEqual(rows.map(\.showTime), [true, true, true])
        XCTAssertEqual(rows.map(\.showSender), [true, false, false]) // 내 말풍선에는 이름 없음
    }

    func testNewDayShowsDateBand() {
        let rows = ChatLayout.rows([
            e("1", me: false, sender: "가", "2026-12-12T14:00:00Z"),
            e("2", me: false, sender: "가", "2026-12-13T14:00:00Z"),
        ])
        XCTAssertEqual(rows.map(\.showDate), [true, true])
    }

    func testSystemMessageHasNoSender() {
        let sys = Entry(id: "2", sender_id: "가", sender_name: "가", text: "가", is_from_me: false,
                        timestamp: "2026-12-13T09:53:00Z", type: "system")
        let rows = ChatLayout.rows([e("1", me: false, sender: "가", "2026-12-13T09:52:01Z"), sys])
        XCTAssertEqual(rows.map(\.showSender), [true, false])
    }
}
