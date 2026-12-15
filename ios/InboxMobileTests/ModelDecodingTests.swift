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

    // MARK: 데스크 모델 이식

    private func room(_ json: String) throws -> Room {
        try JSONDecoder().decode(Room.self, from: Data(json.utf8))
    }

    func testRoomDecodesBoardAndStage() throws {
        let r = try room(#"{"id":"1","display_name":"가","category":"casual","member_count":3,"unread_count":0,"last_message_at":null,"board":{"stage":"payment","revision":4,"position":1.5}}"#)
        XCTAssertEqual(r.board?.revision, 4)
        XCTAssertEqual(r.stageEnum, .payment)
        XCTAssertEqual(r.categoryLabel, "잡담")
        XCTAssertEqual(r.avatarSymbol, "person.2.fill")
    }

    func testRoomBoardFallsBackToNewWhenMissingOrMalformed() throws {
        let missing = try room(#"{"id":"1","display_name":"가","category":null,"member_count":1,"unread_count":0}"#)
        XCTAssertNil(missing.board)
        XCTAssertEqual(missing.stageEnum, .new)
        // 모양이 달라도 방 하나가 목록 전체를 깨뜨리지 않는다
        let bad = try room(#"{"id":"1","display_name":"가","category":"bot","member_count":1,"unread_count":0,"board":{"stage":7}}"#)
        XCTAssertNil(bad.board)
        XCTAssertEqual(bad.categoryLabel, "봇")
        let unknownStage = try room(#"{"id":"1","display_name":"가","category":null,"member_count":1,"unread_count":0,"board":{"stage":"zzz","revision":1}}"#)
        XCTAssertEqual(unknownStage.stageEnum, .new)
    }

    func testRoomChannelMatchesDesk() throws {
        func ch(_ id: String) throws -> MessageChannel {
            try room(#"{"id":"\#(id)","display_name":"가","category":null,"member_count":1,"unread_count":0}"#).channel
        }
        XCTAssertEqual(try ch("manual_sms_1"), .sms)
        XCTAssertEqual(try ch("manual_mail_1"), .mail)
        XCTAssertEqual(try ch("manual_kmong_1"), .external)
        XCTAssertEqual(try ch("18234567890123456"), .kakao)
        XCTAssertFalse(MessageChannel.telegram.connected)
        XCTAssertEqual(MessageChannel.mail.letter, "@")
    }

    func testStageDefaultColors() {
        XCTAssertEqual(Stage.new.defaultColorHex, 0xDC2626)
        XCTAssertEqual(Stage.answered.defaultColorHex, 0x6B7280)
        XCTAssertEqual(Stage.allCases.map(\.title), ["응대필요", "구현진행중", "작업완료", "검수완료", "결제필요", "응대완료"])
    }

    private func entry(_ json: String) throws -> Entry {
        try JSONDecoder().decode(Entry.self, from: Data(json.utf8))
    }

    func testEntryDecodesReplyAttachmentAndFlags() throws {
        let e = try entry(#"{"id":"a","chat_id":"5","sender_id":"9","sender_name":"가","text":"나","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"text","is_edited":true,"is_deleted":false,"reply":{"messageId":"m0","senderId":"9","senderName":"다","text":"라","type":1},"attachment":{"name":"가.pdf","url":"https://example.test/a","w":10}}"#)
        XCTAssertEqual(e.chat_id, "5")
        XCTAssertEqual(e.reply?.messageId, "m0")
        XCTAssertEqual(e.reply?.senderName, "다")
        XCTAssertEqual(e.is_edited, true)
        XCTAssertEqual(e.is_deleted, false)
        XCTAssertTrue(e.hasMedia)
        XCTAssertFalse(e.isPhoto)
        XCTAssertEqual(e.mediaTitle, "가.pdf")
        XCTAssertEqual(e.attachmentCount, 1)
    }

    func testEntryMalformedOptionalFieldsDoNotFailPage() throws {
        let json = #"{"messages":[{"id":"a","sender_id":"9","text":"가","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"text","reply":{"messageId":12},"attachment":"x","is_edited":"y"}],"hasMore":false}"#
        let page = try JSONDecoder().decode(MessagePage.self, from: Data(json.utf8))
        XCTAssertNil(page.messages[0].reply)
        XCTAssertNil(page.messages[0].attachment)
        XCTAssertNil(page.messages[0].is_edited)
        XCTAssertNil(page.syncPending)
        XCTAssertNil(page.deletedMessageIds)
    }

    func testMultiPhotoTitleAndPlaceholderText() throws {
        let e = try entry(#"{"id":"a","sender_id":"9","text":"사진 3장","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"multi_photo","attachment":{"imageUrls":["1","2","3"]}}"#)
        XCTAssertTrue(e.isPhoto)
        XCTAssertEqual(e.mediaTitle, "사진 3장")
        XCTAssertTrue(e.isPlaceholderText)
        XCTAssertEqual(e.bubbleText, "")
        // 글 말풍선의 기존 대체 문구는 그대로
        XCTAssertEqual(e.bodyText, "사진 3장")
    }

    func testPhotoDetectedByMimeAndFileExtension() throws {
        let byMime = try entry(#"{"id":"a","sender_id":"9","text":"","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"text","attachment":{"mt":"image/jpeg"}}"#)
        XCTAssertTrue(byMime.isPhoto)
        XCTAssertEqual(byMime.bubbleText, "")
        let byPath = try entry(#"{"id":"b","sender_id":"9","text":"","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"file","localFilePath":"/x/가.HEIC"}"#)
        XCTAssertTrue(byPath.isPhoto)
        XCTAssertEqual(byPath.mediaTitle, "가.HEIC")
        let plain = try entry(#"{"id":"c","sender_id":"9","text":"","is_from_me":false,"timestamp":"2026-12-13T09:52:50Z","type":"text"}"#)
        XCTAssertFalse(plain.hasMedia)
        XCTAssertEqual(plain.bubbleText, "[메시지]")
    }

    func testMessagePageDecodesSyncFields() throws {
        let json = #"{"messages":[],"hasMore":false,"total":7,"syncPending":true,"syncFailed":false,"historyPending":true,"deletedMessageIds":["x"]}"#
        let page = try JSONDecoder().decode(MessagePage.self, from: Data(json.utf8))
        XCTAssertEqual(page.syncPending, true)
        XCTAssertEqual(page.syncFailed, false)
        XCTAssertEqual(page.historyPending, true)
        XCTAssertEqual(page.deletedMessageIds, ["x"])
    }

    func testIdentityRevisionOptional() throws {
        let with = try JSONDecoder().decode(Identity.self, from: Data(#"{"user":{"id":"1","username":"a","displayName":null,"revision":3,"role":"admin"}}"#.utf8))
        XCTAssertEqual(with.user.revision, 3)
        let without = try JSONDecoder().decode(Identity.self, from: Data(#"{"user":{"id":"1","username":"a","role":"member"}}"#.utf8))
        XCTAssertNil(without.user.revision)
    }
}
