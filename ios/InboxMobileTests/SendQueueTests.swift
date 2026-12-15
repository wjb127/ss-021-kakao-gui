import XCTest
@testable import InboxMobile

/// 보낼 문구 승인 대기열: 읽기는 관리자만, 보내기는 화면에 보인 원문 해시·confirmed 를 같이 보낸다, 결과 판정 (가짜 서버만)
@MainActor
final class SendQueueTests: XCTestCase {
    override func setUp() { StubProtocol.reset() }
    override func tearDown() { StubProtocol.reset() }

    private func makeStore(admin: Bool) -> MobileStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "SendQueueTests")!
        defaults.removePersistentDomain(forName: "SendQueueTests")
        let api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
        let store = MobileStore(api: api)
        store.user = Identity.User(id: "u", username: nil, displayName: nil, role: admin ? "admin" : "viewer")
        return store
    }

    private static let list = Data(#"{"open":[{"id":7,"chatId":"111","roomName":"가","text":"나다","textHash":"h1","source":"kakao-inbox","status":"pending","createdAt":"2026-12-15T09:00:00Z","error":null},{"id":8,"chatId":"112","roomName":"라","text":"마","textHash":"h2","source":"","status":"failed","createdAt":"2026-12-15T09:01:00Z","error":"가"}],"recent":[],"tokenIssued":true,"sendEnabled":true}"#.utf8)

    func testLoadDecodesAndCountsPendingForAdmin() async {
        StubProtocol.handler = { _ in (200, Self.list) }
        let store = makeStore(admin: true)
        await store.loadSendQueue()
        XCTAssertEqual(store.sendQueue.map(\.id), [7, 8])
        XCTAssertEqual(store.pendingSendQueueCount, 1)
        XCTAssertTrue(store.sendQueueSendEnabled)
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/send-queue")
    }

    func testNonAdminDoesNotRequest() async {
        StubProtocol.handler = { _ in (200, Self.list) }
        let store = makeStore(admin: false)
        await store.loadSendQueue()
        XCTAssertTrue(store.sendQueue.isEmpty)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testSendPostsHashConfirmedAndEditedText() async throws {
        StubProtocol.handler = { req in
            req.httpMethod == "POST" ? (200, Data(#"{"ok":true,"target":"가"}"#.utf8)) : (200, Self.list)
        }
        let store = makeStore(admin: true)
        await store.loadSendQueue()
        let item = try XCTUnwrap(store.sendQueue.first)
        let outcome = await store.sendQueued(item, text: "고친 가")
        XCTAssertEqual(outcome, .sent)
        let post = try XCTUnwrap(StubProtocol.requests.first { $0.httpMethod == "POST" })
        let body = try XCTUnwrap(StubProtocol.bodyJSON(post))
        XCTAssertEqual(body["action"] as? String, "send")
        XCTAssertEqual(body["id"] as? Int, 7)
        XCTAssertEqual(body["shownHash"] as? String, "h1")
        XCTAssertEqual(body["text"] as? String, "고친 가")
        XCTAssertEqual(body["confirmed"] as? Bool, true)
        XCTAssertEqual(post.value(forHTTPHeaderField: "Origin"), "https://example.test")
    }

    func testSendOutcomes() async throws {
        let store = makeStore(admin: true)
        StubProtocol.handler = { _ in (200, Self.list) }
        await store.loadSendQueue()
        let item = try XCTUnwrap(store.sendQueue.first)
        // 서버가 확실히 거절 (문구 바뀜) → 실패
        StubProtocol.handler = { req in req.httpMethod == "POST" ? (409, Data(#"{"error":"문구가 바뀌었어요"}"#.utf8)) : (200, Self.list) }
        guard case .failed = await store.sendQueued(item, text: item.text) else { return XCTFail("409 는 실패") }
        // 5xx 는 서버가 보냈을 수 있다 → 결과 모름
        StubProtocol.handler = { req in req.httpMethod == "POST" ? (500, Data(#"{"error":"가"}"#.utf8)) : (200, Self.list) }
        let unknown = await store.sendQueued(item, text: item.text)
        XCTAssertEqual(unknown, .unknown)
    }

    func testDiscardBody() throws {
        let item = SendQueueItem(id: 3, chatId: "1", roomName: "가", text: "나", textHash: "h", source: "", status: "pending",
                                 createdAt: "", error: nil)
        let body = SendQueuePaths.discardBody(item)
        XCTAssertEqual(body["action"] as? String, "discard")
        XCTAssertEqual(body["id"] as? Int, 3)
        XCTAssertNil(body["confirmed"])
    }
}
