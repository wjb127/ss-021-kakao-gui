import XCTest
@testable import InboxMobile

final class ModelDecodingTests: XCTestCase {
    func testRoomDecodesAndNamesUnknown() throws {
        let json = #"[{"id":"1","display_name":"(unknown)","category":"client","member_count":2,"unread_count":3,"last_message_at":"2026-12-13T09:52:50Z","last_message_preview":"가","board":null}]"#
        let rooms = try JSONDecoder().decode([Room].self, from: Data(json.utf8))
        XCTAssertEqual(rooms[0].name, "(멤버 2명)")
        XCTAssertTrue(rooms[0].isClient)
    }

    func testEntryBodyUsesNormalizedTextAndMediaFallback() throws {
        let json = #"{"messages":[{"id":"a","sender_id":"9","sender_name":"가","text":"가\r나","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"text"},{"id":"b","sender_id":"9","sender_name":null,"text":"","is_from_me":true,"timestamp":"2026-12-13T09:53:00Z","type":"photo"}],"hasMore":true,"total":2}"#
        let page = try JSONDecoder().decode(MessagePage.self, from: Data(json.utf8))
        XCTAssertEqual(page.messages[0].bodyText, "가\n나")
        XCTAssertEqual(page.messages[1].bodyText, "[사진]")
        XCTAssertEqual(page.messages[1].senderDisplay, "나")
        XCTAssertTrue(page.hasMore)
    }

    func testDateTextParsesBothIsoForms() {
        XCTAssertNotNil(DateText.parse("2026-12-13T09:52:50Z"))
        XCTAssertNotNil(DateText.parse("2026-12-13T09:52:50.123Z"))
        XCTAssertNil(DateText.parse("어제"))
    }
}
