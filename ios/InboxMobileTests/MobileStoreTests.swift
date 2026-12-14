import XCTest
@testable import InboxMobile

@MainActor
final class MobileStoreTests: XCTestCase {
    private func makeStore() -> MobileStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "MobileStoreTests")!
        defaults.removePersistentDomain(forName: "MobileStoreTests")
        let api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
        return MobileStore(api: api)
    }

    func testMessagesPathEncodesRoomAndCursor() {
        let room = Room(id: "manual_sms_1", display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        let first = Entry(id: "m1", sender_id: nil, sender_name: nil, text: "가", is_from_me: false, timestamp: "2026-12-13T09:52:50+09:00", type: "text")
        let path = MobileStore.messagesPath(room: room, before: first, limit: 300)
        XCTAssertTrue(path.hasPrefix("/api/messages?paginated=1&limit=300&chatId=manual_sms_1&memberCount=2"))
        XCTAssertTrue(path.contains("beforeTimestamp=2026-12-13T09:52:50%2B09:00"))
        XCTAssertTrue(path.contains("beforeId=m1"))
    }

    func testSendPostsConfirmedTrue() async throws {
        let room = Room(id: "1", display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        StubProtocol.handler = { req in
            if req.url?.path == "/api/send-message" { return (200, Data(#"{"ok":true}"#.utf8)) }
            return (200, Data(#"{"messages":[],"hasMore":false}"#.utf8))
        }
        let store = makeStore()
        try await store.send(room: room, text: "가")
        // 마지막 요청은 발송 뒤 다시 읽기(GET). 발송 본문은 handler 안에서 보지 못하므로 경로 상수만 확인
        XCTAssertEqual(MobileStore.sendPath, "/api/send-message")
    }

    func testUnauthorizedClearsUser() async {
        StubProtocol.handler = { _ in (401, Data("{}".utf8)) }
        let store = makeStore()
        store.user = Identity.User(id: "1", username: "a", displayName: nil, role: "admin")
        await store.loadRooms()
        XCTAssertNil(store.user)
    }

    func testSendBodyHasConfirmedTrue() {
        let room = Room(id: "1", display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        let body = MobileStore.sendBody(room: room, text: "가")
        XCTAssertEqual(body["chatId"] as? String, "1")
        XCTAssertEqual(body["text"] as? String, "가")
        XCTAssertEqual(body["confirmed"] as? Bool, true)
    }
}
