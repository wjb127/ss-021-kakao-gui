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

    func testDateTextParsesOffsetSameAsZulu() {
        XCTAssertEqual(DateText.parse("2026-12-13T18:52:50+09:00"), DateText.parse("2026-12-13T09:52:50Z"))
    }

    func testRoomDecodesWithMissingKeys() throws {
        let json = #"{"id":"manual_1","display_name":"가","category":null,"member_count":1,"unread_count":0,"last_message_at":null}"#
        let room = try JSONDecoder().decode(Room.self, from: Data(json.utf8))
        XCTAssertEqual(DateText.relative(room.last_message_at), "")
        XCTAssertFalse(room.canSendKakao)
    }

    func testRelativeIsEmptyForEmptyString() throws {
        let json = #"{"id":"2","display_name":"가","category":null,"member_count":1,"unread_count":0,"last_message_at":""}"#
        let room = try JSONDecoder().decode(Room.self, from: Data(json.utf8))
        XCTAssertEqual(DateText.relative(room.last_message_at), "")
    }

    func testEntryWithoutSenderNameUsesSenderIdSuffix() throws {
        let json = #"{"id":"a","sender_id":"1234567890","text":"가","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"text"}"#
        let e = try JSONDecoder().decode(Entry.self, from: Data(json.utf8))
        XCTAssertEqual(e.senderDisplay, "567890")
    }

    func testEmptyTextLabelsByType() throws {
        func entry(_ type: String) throws -> Entry {
            let json = #"{"id":"a","sender_id":"9","sender_name":"가","text":"","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"\#(type)"}"#
            return try JSONDecoder().decode(Entry.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try entry("system").bodyText, "[메시지]")
        XCTAssertEqual(try entry("multi_photo").bodyText, "[사진]")
        XCTAssertEqual(try entry("image").bodyText, "[사진]")
        XCTAssertEqual(try entry("video").bodyText, "[동영상]")
    }

    func testAutoStateDecodesWithoutOptionals() throws {
        let json = #"{"enabled":true,"deploy":false,"master":true,"projectPaths":["/x"],"status":{"waitSec":120,"running":false,"session":"none","log":[]}}"#
        let a = try JSONDecoder().decode(AutoState.self, from: Data(json.utf8))
        XCTAssertNil(a.replyOnly)
        XCTAssertNil(a.actionResult)
    }

    func testIdentityDecodes() throws {
        let json = #"{"user":{"id":"1","username":"a","displayName":null,"revision":3,"role":"admin"}}"#
        let i = try JSONDecoder().decode(Identity.self, from: Data(json.utf8))
        XCTAssertEqual(i.user.role, "admin")
    }

    func testRoomEqualityIgnoresUnreadCount() throws {
        func room(_ unread: Int) throws -> Room {
            let json = #"{"id":"1","display_name":"가","category":null,"member_count":1,"unread_count":\#(unread),"last_message_at":null}"#
            return try JSONDecoder().decode(Room.self, from: Data(json.utf8))
        }
        let a = try room(0), b = try room(5)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.hashValue, b.hashValue)
    }
}
