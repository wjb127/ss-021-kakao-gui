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

    override func setUp() {
        StubProtocol.reset()
    }

    override func tearDown() {
        StubProtocol.reset()
    }

    private func room(_ id: String = "1") -> Room {
        Room(id: id, display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
    }

    private func entry(_ id: String, _ minute: Int) -> Entry {
        Entry(id: id, sender_id: nil, sender_name: nil, text: "가", is_from_me: false,
              timestamp: String(format: "2026-12-13T09:%02d:00+09:00", minute), type: "text")
    }

    /// 서버가 주는 모양 그대로의 JSON
    private func pageJSON(_ items: [(String, Int)], hasMore: Bool) -> Data {
        let list = items.map { id, minute in
            String(format: #"{"id":"%@","sender_id":null,"sender_name":null,"text":"가","is_from_me":false,"timestamp":"2026-12-13T09:%02d:00+09:00","type":"text"}"#, id, minute)
        }.joined(separator: ",")
        return Data(#"{"messages":[\#(list)],"hasMore":\#(hasMore)}"#.utf8)
    }

    func testMessagesPathEncodesRoomAndCursor() {
        let room = Room(id: "manual_sms_1", display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        let first = entry("m1", 52)
        let path = MobileStore.messagesPath(room: room, before: first, limit: 300)
        XCTAssertTrue(path.hasPrefix("/api/messages?paginated=1&limit=300&chatId=manual_sms_1&memberCount=2"))
        XCTAssertTrue(path.contains("beforeTimestamp=2026-12-13T09:52:00%2B09:00"))
        XCTAssertTrue(path.contains("beforeId=m1"))
    }

    func testAutoStateEncodesPlusInChatId() async {
        StubProtocol.handler = { _ in (200, Data(#"{"enabled":false,"deploy":false,"master":false,"projectPaths":[]}"#.utf8)) }
        let store = makeStore()
        _ = try? await store.autoState(room: room("a+b c"))
        let url = StubProtocol.lastRequest?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("chatId=a%2Bb%20c"), url)
    }

    // MARK: 메시지 불러오기

    func testRefreshKeepsOlderMessages() async {
        let store = makeStore()
        let r = room()
        StubProtocol.handler = { req in
            let isOlder = req.url?.query?.contains("beforeId") == true
            if isOlder { return (200, self.pageJSON([("m1", 1), ("m2", 2)], hasMore: false)) }
            return (200, self.pageJSON([("m3", 3), ("m4", 4)], hasMore: true))
        }
        await store.loadMessages(room: r)
        XCTAssertEqual(store.entries.map(\.id), ["m3", "m4"])
        XCTAssertTrue(store.hasMore)
        await store.loadMessages(room: r, older: true)
        XCTAssertEqual(store.entries.map(\.id), ["m1", "m2", "m3", "m4"])
        XCTAssertFalse(store.hasMore)

        // 새로고침: 최근 페이지에 새 메시지가 하나 늘었다
        StubProtocol.handler = { _ in (200, self.pageJSON([("m3", 3), ("m4", 4), ("m5", 5)], hasMore: true)) }
        await store.loadMessages(room: r)
        XCTAssertEqual(store.entries.map(\.id), ["m1", "m2", "m3", "m4", "m5"])
        XCTAssertFalse(store.hasMore, "더 오래된 메시지가 남아 있으면 hasMore 를 유지한다")
    }

    func testFirstOpenReplacesAndTrustsServerOrder() async {
        let store = makeStore()
        StubProtocol.handler = { _ in (200, self.pageJSON([("m9", 9), ("m2", 2)], hasMore: true)) }
        await store.loadMessages(room: room())
        XCTAssertEqual(store.entries.map(\.id), ["m9", "m2"], "클라이언트에서 재정렬하지 않는다")
        XCTAssertTrue(store.hasMore)
        XCTAssertEqual(store.currentRoomID, "1")
    }

    func testSwitchingRoomDropsLateResponseOfPreviousRoom() async {
        let store = makeStore()
        StubProtocol.handler = { req in
            let chat = req.url?.query?.contains("chatId=A") == true ? "A" : "B"
            return (200, self.pageJSON([(chat + "1", 1)], hasMore: false))
        }
        let a = room("A"), b = room("B")
        // A 를 먼저 시작시키고(현재 방이 A 가 될 때까지 양보), 그다음 B 로 바꾼다. 늦게 온 A 응답은 버려져야 한다
        let first = Task { await store.loadMessages(room: a) }
        while store.currentRoomID != "A" { await Task.yield() }
        await store.loadMessages(room: b)
        await first.value
        XCTAssertEqual(store.currentRoomID, "B")
        XCTAssertEqual(store.entries.map(\.id), ["B1"])
    }

    // MARK: 발송

    func testSendPostsConfirmedTrueThenReloads() async {
        let r = room()
        StubProtocol.handler = { req in
            if req.url?.path == "/api/send-message" { return (200, Data(#"{"ok":true}"#.utf8)) }
            return (200, self.pageJSON([], hasMore: false))
        }
        let store = makeStore()
        // 대화창이 이 방을 연 상태 (발송 뒤 다시 읽기는 열린 방일 때만 한다)
        await store.loadMessages(room: r)
        StubProtocol.requests.removeAll()
        let outcome = await store.send(room: r, text: "가")
        XCTAssertEqual(outcome, .sent)
        XCTAssertFalse(store.sending)
        XCTAssertEqual(StubProtocol.requests.count, 2)
        let post = StubProtocol.requests[0]
        XCTAssertEqual(post.url?.path, MobileStore.sendPath)
        XCTAssertEqual(post.httpMethod, "POST")
        let body = StubProtocol.bodyJSON(post)
        XCTAssertEqual(body?["confirmed"] as? Bool, true)
        XCTAssertEqual(body?["chatId"] as? String, "1")
        XCTAssertEqual(body?["text"] as? String, "가")
        let reload = StubProtocol.requests[1]
        XCTAssertEqual(reload.httpMethod, "GET")
        XCTAssertEqual(reload.url?.path, "/api/messages")
    }

    func testSendNetworkErrorIsUnknownAndReloads() async {
        StubProtocol.failure = { req in
            req.url?.path == "/api/send-message" ? URLError(.networkConnectionLost) : nil
        }
        StubProtocol.handler = { _ in (200, self.pageJSON([("m1", 1)], hasMore: false)) }
        let store = makeStore()
        let r = room()
        await store.loadMessages(room: r)
        let outcome = await store.send(room: r, text: "나")
        XCTAssertEqual(outcome, .unknown)
        XCTAssertEqual(StubProtocol.requests.last?.httpMethod, "GET")
        XCTAssertEqual(StubProtocol.requests.last?.url?.path, "/api/messages")
        XCTAssertEqual(store.entries.map(\.id), ["m1"])
    }

    func testSendForOtherRoomDoesNotTouchCurrentRoom() async {
        StubProtocol.handler = { req in
            if req.url?.path == "/api/send-message" { return (200, Data(#"{"ok":true}"#.utf8)) }
            let chat = req.url?.query?.contains("chatId=A") == true ? "A" : "B"
            return (200, self.pageJSON([(chat + "1", 1)], hasMore: false))
        }
        let store = makeStore()
        // A 에서 보내는 사이 B 로 옮긴 상황을 단순화: B 를 연 상태에서 A 로 보낸다
        await store.loadMessages(room: room("B"))
        StubProtocol.requests.removeAll()
        let outcome = await store.send(room: room("A"), text: "가")
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(store.currentRoomID, "B")
        XCTAssertEqual(store.entries.map(\.id), ["B1"])
        XCTAssertEqual(StubProtocol.requests.map { $0.url?.path }, [MobileStore.sendPath], "다른 방을 다시 읽지 않는다")
    }

    func testSendServerRejectionIsFailedWithMessage() async {
        StubProtocol.handler = { _ in (400, Data(#"{"error":"발송이 꺼져 있어요"}"#.utf8)) }
        let store = makeStore()
        let outcome = await store.send(room: room(), text: "가")
        XCTAssertEqual(outcome, .failed("발송이 꺼져 있어요"))
        XCTAssertEqual(StubProtocol.requests.count, 1, "확실히 거절됐으면 다시 읽지 않는다")
    }

    func testSendServer5xxIsUnknown() async {
        StubProtocol.handler = { req in
            req.url?.path == "/api/send-message"
                ? (502, Data("{}".utf8))
                : (200, self.pageJSON([("m1", 1)], hasMore: false))
        }
        let store = makeStore()
        let outcome = await store.send(room: room(), text: "가")
        XCTAssertEqual(outcome, .unknown, "5xx 는 서버가 보냈을 수 있어 재시도하면 안 된다")
    }

    func testSendForbiddenKeepsServerMessage() async {
        StubProtocol.handler = { _ in (403, Data(#"{"error":"발송이 꺼져 있어요"}"#.utf8)) }
        let store = makeStore()
        let outcome = await store.send(room: room(), text: "가")
        XCTAssertEqual(outcome, .failed("발송이 꺼져 있어요"))
    }

    func testSendUnauthorizedLogsOut() async {
        StubProtocol.handler = { _ in (401, Data("{}".utf8)) }
        let store = makeStore()
        store.user = Identity.User(id: "1", username: "a", displayName: nil, role: "admin")
        let outcome = await store.send(room: room(), text: "가")
        XCTAssertNil(store.user)
        if case .failed = outcome {} else { XCTFail("failed 여야 함: \(outcome)") }
    }

    func testSendWhileSendingIsRejected() async {
        StubProtocol.handler = { req in
            if req.url?.path == "/api/send-message" { return (200, Data("{}".utf8)) }
            return (200, self.pageJSON([], hasMore: false))
        }
        let store = makeStore()
        let r = room()
        async let first = store.send(room: r, text: "가")
        async let second = store.send(room: r, text: "가")
        let results = await [first, second]
        XCTAssertEqual(results.filter { $0 == .sent }.count, 1)
        XCTAssertTrue(results.contains(.failed("발송 중이에요.")))
        XCTAssertEqual(StubProtocol.requests.filter { $0.url?.path == "/api/send-message" }.count, 1)
    }

    // MARK: 로그인 상태

    func testUnauthorizedClearsUser() async {
        StubProtocol.handler = { _ in (401, Data("{}".utf8)) }
        let store = makeStore()
        store.user = Identity.User(id: "1", username: "a", displayName: nil, role: "admin")
        store.rooms = [room()]
        store.entries = [entry("m1", 1)]
        await store.loadRooms()
        XCTAssertNil(store.user)
        XCTAssertTrue(store.rooms.isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testRestoreNetworkErrorKeepsLoggedInUser() async {
        StubProtocol.failure = { _ in URLError(.notConnectedToInternet) }
        let store = makeStore()
        store.user = Identity.User(id: "1", username: "a", displayName: nil, role: "admin")
        await store.restore()
        XCTAssertNotNil(store.user)
        XCTAssertFalse(store.issue.isEmpty)
        XCTAssertFalse(store.restoring)
    }

    func testRestoreNetworkErrorOnFirstRunShowsIssue() async {
        StubProtocol.failure = { _ in URLError(.notConnectedToInternet) }
        let store = makeStore()
        await store.restore()
        XCTAssertNil(store.user)
        XCTAssertFalse(store.issue.isEmpty)
    }

    func testRestoreUnauthorizedClearsUser() async {
        StubProtocol.handler = { _ in (401, Data("{}".utf8)) }
        let store = makeStore()
        store.user = Identity.User(id: "1", username: "a", displayName: nil, role: "admin")
        await store.restore()
        XCTAssertNil(store.user)
    }

    func testLogoutClearsSessionCookieEvenWhenRequestFails() async throws {
        StubProtocol.failure = { _ in URLError(.notConnectedToInternet) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "example.test", .path: "/", .name: "kakao_team_session", .value: "가", .secure: "TRUE",
        ]))
        HTTPCookieStorage.shared.setCookie(cookie)
        let store = makeStore()
        store.user = Identity.User(id: "1", username: "a", displayName: nil, role: "admin")
        store.rooms = [room()]
        store.entries = [entry("m1", 1)]
        store.hasMore = true
        store.issue = "x"
        await store.logout()
        let left = HTTPCookieStorage.shared.cookies?.filter { $0.name == "kakao_team_session" } ?? []
        XCTAssertTrue(left.isEmpty)
        XCTAssertNil(store.user)
        XCTAssertTrue(store.rooms.isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(store.hasMore)
        XCTAssertEqual(store.issue, "")
        XCTAssertNil(store.currentRoomID)
    }

    // MARK: 데스크 이식: 메시지 수 · 동기화 · 삭제 · 목록 버전

    func testTotalAndSyncPendingFollowServerAndResetOnRoomSwitch() async {
        let store = makeStore()
        StubProtocol.handler = { _ in
            (200, Data(#"{"messages":[{"id":"m1","sender_id":null,"sender_name":null,"text":"가","is_from_me":false,"timestamp":"2026-12-13T09:01:00+09:00","type":"text"}],"hasMore":true,"total":250,"syncPending":true}"#.utf8))
        }
        await store.loadMessages(room: room("1"))
        XCTAssertEqual(store.totalMessages, 250)
        XCTAssertTrue(store.syncPending)

        // total 이 없으면 불러온 수, 동기화 끝
        StubProtocol.handler = { _ in (200, self.pageJSON([("m9", 1), ("m10", 2)], hasMore: false)) }
        await store.loadMessages(room: room("2"))
        XCTAssertEqual(store.totalMessages, 2)
        XCTAssertFalse(store.syncPending)
    }

    func testRefreshDropsDeletedMessagesFromKeptOlder() async {
        let store = makeStore()
        let r = room()
        StubProtocol.handler = { req in
            if req.url?.query?.contains("beforeId") == true { return (200, self.pageJSON([("m1", 1), ("m2", 2)], hasMore: false)) }
            return (200, self.pageJSON([("m3", 3), ("m4", 4)], hasMore: true))
        }
        await store.loadMessages(room: r)
        await store.loadMessages(room: r, older: true)
        XCTAssertEqual(store.entries.map(\.id), ["m1", "m2", "m3", "m4"])

        StubProtocol.handler = { _ in
            let list = [("m3", 3), ("m4", 4)].map { id, minute in
                String(format: #"{"id":"%@","sender_id":null,"sender_name":null,"text":"가","is_from_me":false,"timestamp":"2026-12-13T09:%02d:00+09:00","type":"text"}"#, id, minute)
            }.joined(separator: ",")
            return (200, Data(#"{"messages":[\#(list)],"hasMore":true,"deletedMessageIds":["m1"]}"#.utf8))
        }
        await store.loadMessages(room: r)
        XCTAssertEqual(store.entries.map(\.id), ["m2", "m3", "m4"])
    }

    func testLoadRoomsBumpsVersionEvenWhenIdsSame() async {
        let store = makeStore()
        // 목록은 로그인 상태에서만 넣는다
        store.user = Identity.User(id: "1", username: "a", displayName: nil, role: "admin")
        StubProtocol.handler = { _ in (200, Data(#"[{"id":"1","display_name":"가","category":"client","member_count":2,"unread_count":0}]"#.utf8)) }
        await store.loadRooms()
        let first = store.roomsVersion
        StubProtocol.handler = { _ in (200, Data(#"[{"id":"1","display_name":"가","category":"client","member_count":2,"unread_count":4,"board":{"stage":"progress","revision":2}}]"#.utf8)) }
        await store.loadRooms()
        XCTAssertEqual(store.roomsVersion, first + 1)
        XCTAssertEqual(store.rooms.first?.unread_count, 4)
        XCTAssertEqual(store.rooms.first?.stageEnum, .progress)
    }
}
