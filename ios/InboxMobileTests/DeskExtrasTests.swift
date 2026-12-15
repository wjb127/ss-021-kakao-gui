import XCTest
@testable import InboxMobile

/// 4번 묶음: 설정 · 텔레그램 · 외부 알림 묶음 · 대화 복원 · 웹 페이지 · 서버 상태 · 단계 색.
/// 모두 StubProtocol 로만 확인한다 (실서버 상태를 바꾸는 요청 없음)
@MainActor
final class DeskExtrasTests: XCTestCase {
    private func makeStore(admin: Bool = true) -> MobileStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "DeskExtrasTests")!
        defaults.removePersistentDomain(forName: "DeskExtrasTests")
        let api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
        let store = MobileStore(api: api)
        store.user = Identity.User(id: "u1", username: "가", displayName: "가", role: admin ? "admin" : "member")
        return store
    }

    override func setUp() { StubProtocol.reset() }
    override func tearDown() { StubProtocol.reset() }

    private func requests(_ path: String) -> [URLRequest] {
        StubProtocol.requests.filter { $0.url?.path == path }
    }

    private func threadJSON(_ id: Int, channel: String = "kmong", title: String = "가", count: Int = 1) -> String {
        #"{"id":\#(id),"threadKey":"\#(channel)","channel":"\#(channel)","chatId":null,"title":"\#(title)","actionable":true,"status":"open","firstAt":"2026-12-01T00:00:00.000Z","lastAt":"2026-12-02T00:00:00.000Z","doneAt":null,"notified":false,"messageCount":\#(count),"preview":"나"}"#
    }

    // MARK: 설정 (GET member · POST admin)

    func testLoadSettingsKeepsOnlyDeskKeys() async throws {
        StubProtocol.handler = { _ in
            (200, Data(#"{"send_enabled":"1","worker_enabled":"0","poll_interval_sec":"30","telegram_enabled":"1","telegram_bot_token":"가","telegram_chat_id":"나","app_url":"","external_notify_enabled":"0","auto_dispatch_enabled":"1","claude_skip_permissions":"1","extract_enabled":"1"}"#.utf8))
        }
        let values = try await makeStore().loadSettings()
        let req = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(req.url?.absoluteString, "https://example.test/api/settings")
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(Set(values.keys), Set(SettingsPaths.allowed), "데스크 화면 키 9개만 남긴다")
        XCTAssertNil(values["claude_skip_permissions"])
        XCTAssertEqual(values["auto_dispatch_enabled"], "1")
    }

    func testSaveSettingsPostsStringValuesWithOrigin() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
        try await makeStore().saveSettings(["send_enabled": "1", "poll_interval_sec": "60", "telegram_chat_id": "나"])
        let req = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(req.url?.path, "/api/settings")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Origin"), "https://example.test")
        let body = try XCTUnwrap(StubProtocol.bodyJSON(req))
        XCTAssertEqual(body as? [String: String], ["send_enabled": "1", "poll_interval_sec": "60", "telegram_chat_id": "나"])
    }

    func testSaveSettingsForbiddenThrowsServerMessage() async {
        StubProtocol.handler = { _ in (403, Data(#"{"error":"관리자만 가능합니다"}"#.utf8)) }
        do {
            try await makeStore(admin: false).saveSettings(["send_enabled": "1"])
            XCTFail("403 은 던져야 한다")
        } catch {
            XCTAssertEqual(error.localizedDescription, "관리자만 가능합니다")
        }
    }

    func testTelegramInitPathAndChatId() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"ok":true,"chatId":"12345"}"#.utf8)) }
        let chatId = try await makeStore().telegramInit()
        let req = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(req.url?.path, "/api/telegram/init")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(StubProtocol.bodyJSON(req)?.isEmpty, true, "body 는 빈 객체")
        XCTAssertEqual(chatId, "12345")
    }

    func testTestPushPathAndResult() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"ok":false}"#.utf8)) }
        let store = makeStore()
        let failed = try await store.testPush()
        XCTAssertFalse(failed, "ok:false 는 '전송 실패'")
        StubProtocol.handler = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
        let ok = try await store.testPush()
        XCTAssertTrue(ok)
        let req = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(req.url?.path, "/api/test-push")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(StubProtocol.bodyJSON(req)?.isEmpty, true)
    }

    // MARK: 단계 색 (데스크와 같은 키·형식)

    func testStageColorsPersistInDeskFormat() {
        let defaults = UserDefaults(suiteName: "DeskExtrasTests.colors")!
        defaults.removePersistentDomain(forName: "DeskExtrasTests.colors")
        let colors = StageColors(defaults: defaults)
        XCTAssertEqual(colors.hex(for: .new), 0xDC2626, "기본색")
        colors.set(red: 1, green: 0.5, blue: 0, for: .progress)
        XCTAssertEqual(colors.hex(for: .progress), 0xFF8000)
        XCTAssertEqual(defaults.dictionary(forKey: "desk.stageColors") as? [String: Int], ["progress": 0xFF8000])
        // 다시 열어도 같은 값
        XCTAssertEqual(StageColors(defaults: defaults).hex(for: .progress), 0xFF8000)
        colors.resetAll()
        XCTAssertEqual(colors.hex(for: .progress), 0x6366F1)
        XCTAssertEqual(defaults.dictionary(forKey: "desk.stageColors") as? [String: Int], [:])
    }

    // MARK: 외부 알림 묶음

    func testExternalListAndDetailDecode() async throws {
        let list = threadJSON(7, title: "") + "," + threadJSON(8, channel: "soomgo")
        StubProtocol.handler = { req in
            if req.url?.query == "id=7" {
                return (200, Data(#"{"thread":\#(self.threadJSON(7, title: "")),"messages":[{"id":1,"threadId":7,"recId":99,"body":"가","at":"2026-12-02T00:00:00.000Z"}]}"#.utf8))
            }
            return (200, Data(#"{"threads":[\#(list)]}"#.utf8))
        }
        let store = makeStore()
        await store.loadExternal()
        XCTAssertEqual(StubProtocol.lastRequest?.url?.absoluteString, "https://example.test/api/external")
        XCTAssertEqual(store.externalThreads.map(\.id), [7, 8])
        XCTAssertEqual(store.externalThreads[0].safeTitle, "크몽", "제목이 비면 채널 이름")
        XCTAssertEqual(store.externalThreads[1].channelLabel, "숨고")
        XCTAssertEqual(store.externalThreads[1].siteURL?.absoluteString, "https://soomgo.com/pro/chats")
        XCTAssertEqual(store.externalThreads[0].siteURL?.absoluteString, "https://kmong.com/inboxes")

        store.selectExternal(7)
        await store.loadExternalDetail(7)
        XCTAssertEqual(StubProtocol.lastRequest?.url?.absoluteString, "https://example.test/api/external?id=7")
        XCTAssertEqual(store.externalDetail?.thread.id, 7)
        XCTAssertEqual(store.externalDetail?.messages.map(\.body), ["가"])
    }

    func testExternalNotLoadedForMember() async {
        let store = makeStore(admin: false)
        await store.loadExternal()
        XCTAssertTrue(StubProtocol.requests.isEmpty, "관리자가 아니면 /api/external 을 부르지 않는다")
        XCTAssertTrue(store.externalThreads.isEmpty)
    }

    func testExternalListFailureIsToastNotIssue() async {
        StubProtocol.handler = { _ in (500, Data(#"{"error":"가"}"#.utf8)) }
        let store = makeStore()
        await store.loadExternal()
        XCTAssertEqual(store.issue, "")
        XCTAssertEqual(store.toast?.style, .error)
    }

    func testExternalDetail404ClearsSelectionAndReloadsList() async {
        StubProtocol.handler = { req in
            req.url?.query == "id=7" ? (404, Data(#"{"error":"묶음을 찾지 못했어요."}"#.utf8)) : (200, Data(#"{"threads":[]}"#.utf8))
        }
        let store = makeStore()
        store.selectExternal(7)
        await store.loadExternalDetail(7)
        XCTAssertNil(store.selectedExternal)
        XCTAssertEqual(requests("/api/external").last?.url?.query, nil, "목록을 다시 읽는다")
    }

    func testCompleteExternalBodyAndOpensNext() async throws {
        var listCall = 0
        StubProtocol.handler = { req in
            if req.httpMethod == "POST" { return (200, Data(#"{"ok":true}"#.utf8)) }
            if req.url?.query?.hasPrefix("id=") == true {
                return (200, Data(#"{"thread":\#(self.threadJSON(9)),"messages":[]}"#.utf8))
            }
            listCall += 1
            let threads = listCall == 1 ? [self.threadJSON(7), self.threadJSON(8), self.threadJSON(9)] : [self.threadJSON(7), self.threadJSON(9)]
            return (200, Data(#"{"threads":[\#(threads.joined(separator: ","))]}"#.utf8))
        }
        let store = makeStore()
        await store.loadExternal()
        store.selectExternal(8)
        await store.completeExternal(8)

        let post = try XCTUnwrap(requests("/api/external").first { $0.httpMethod == "POST" })
        let body = try XCTUnwrap(StubProtocol.bodyJSON(post))
        XCTAssertEqual(body["id"] as? Int, 8)
        XCTAssertEqual(body["status"] as? String, "done")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Origin"), "https://example.test")
        XCTAssertEqual(store.selectedExternal, 9, "같은 자리의 다음 묶음을 연다 (데스크와 같음)")
        XCTAssertEqual(store.toast?.message, "완료 처리했습니다")
    }

    func testNextAfterComplete() {
        let t = { (id: Int) in try! JSONDecoder().decode(ExternalThread.self, from: Data(self.threadJSON(id).utf8)) }
        XCTAssertEqual(ExternalPaths.next(after: 3, oldIndex: 2, remaining: [t(1), t(2)]), 2, "끝이면 마지막")
        XCTAssertEqual(ExternalPaths.next(after: 1, oldIndex: 0, remaining: [t(2)]), 2)
        XCTAssertNil(ExternalPaths.next(after: 1, oldIndex: 0, remaining: []))
    }

    func testMergeExternalSendsAllPickedSources() async throws {
        StubProtocol.handler = { req in
            if req.httpMethod == "POST" { return (200, Data(#"{"ok":true,"moved":3}"#.utf8)) }
            if req.url?.query?.hasPrefix("id=") == true {
                return (200, Data(#"{"thread":\#(self.threadJSON(7, count: 4)),"messages":[]}"#.utf8))
            }
            return (200, Data(#"{"threads":[\#(self.threadJSON(7, count: 4))]}"#.utf8))
        }
        let store = makeStore()
        await store.mergeExternal(into: 7, from: [8, 7, 9])
        let post = try XCTUnwrap(requests("/api/external").first { $0.httpMethod == "POST" })
        let body = try XCTUnwrap(StubProtocol.bodyJSON(post))
        XCTAssertEqual(body["action"] as? String, "merge")
        XCTAssertEqual(body["targetId"] as? Int, 7)
        XCTAssertEqual(body["sourceIds"] as? [Int], [8, 9], "자기 자신은 빼고 고른 것 모두")
        XCTAssertEqual(store.selectedExternal, 7, "합친 뒤 target 을 연다")
        XCTAssertEqual(store.externalDetail?.thread.messageCount, 4)
        XCTAssertEqual(store.toast?.message, "묶음을 합쳤습니다")
    }

    func testMergeCandidatesSameChannelOnly() {
        let decode = { (json: String) in try! JSONDecoder().decode(ExternalThread.self, from: Data(json.utf8)) }
        let target = decode(threadJSON(1))
        let all = [target, decode(threadJSON(2)), decode(threadJSON(3, channel: "soomgo"))]
        XCTAssertEqual(ExternalPaths.mergeCandidates(all, target: target).map(\.id), [2])
    }

    func testRenameExternalTrimsAndSkipsEmpty() async throws {
        StubProtocol.handler = { req in
            req.httpMethod == "POST" ? (200, Data(#"{"ok":true}"#.utf8)) : (200, Data(#"{"threads":[]}"#.utf8))
        }
        let store = makeStore()
        await store.renameExternal(5, title: "   ")
        XCTAssertTrue(StubProtocol.requests.isEmpty, "빈 제목은 보내지 않는다")

        await store.renameExternal(5, title: "  가 고객 ")
        let post = try XCTUnwrap(requests("/api/external").first { $0.httpMethod == "POST" })
        let body = try XCTUnwrap(StubProtocol.bodyJSON(post))
        XCTAssertEqual(body["action"] as? String, "rename")
        XCTAssertEqual(body["id"] as? Int, 5)
        XCTAssertEqual(body["title"] as? String, "가 고객")
        XCTAssertEqual(store.toast?.message, "제목을 바꿨습니다")
    }

    func testExternalFilterByQuery() {
        let decode = { (json: String) in try! JSONDecoder().decode(ExternalThread.self, from: Data(json.utf8)) }
        let threads = [decode(threadJSON(1, title: "가")), decode(threadJSON(2, title: "다"))]
        XCTAssertEqual(ExternalPaths.filter(threads, query: "").map(\.id), [1, 2])
        XCTAssertEqual(ExternalPaths.filter(threads, query: "다").map(\.id), [2])
        XCTAssertEqual(ExternalPaths.filter(threads, query: "나").map(\.id), [1, 2], "미리보기도 검색")
    }

    func testLogoutClearsExternal() async {
        StubProtocol.handler = { _ in (200, Data(#"{"threads":[\#(self.threadJSON(1))]}"#.utf8)) }
        let store = makeStore()
        await store.loadExternal()
        store.selectExternal(1)
        await store.logout()
        XCTAssertTrue(store.externalThreads.isEmpty)
        XCTAssertNil(store.selectedExternal)
    }

    func testOpenRoomClosesExternal() async {
        let store = makeStore()
        store.rooms = [Room(id: "c1", display_name: "가", category: "client", member_count: 2, unread_count: 0,
                            last_message_at: nil, last_message_preview: nil)]
        store.selectExternal(3)
        await store.openRoom("c1")
        XCTAssertNil(store.selectedExternal)
        XCTAssertEqual(store.inboxPath.map(\.id), ["c1"])
    }

    // MARK: 대화 복원 (POST /api/parse-kmong)

    func testRestoreChatBody() async throws {
        StubProtocol.handler = { req in
            req.url?.path == "/api/parse-kmong" ? (200, Data(#"{"count":3,"skipped":0}"#.utf8)) : (200, Data(#"{"messages":[],"hasMore":false}"#.utf8))
        }
        let room = Room(id: "manual_1", display_name: "가", category: nil, member_count: 1, unread_count: 0,
                        last_message_at: nil, last_message_preview: nil)
        let count = try await makeStore().restoreChat(room: room, rawText: "가\n나", mode: "append")
        XCTAssertEqual(count, 3)
        let req = try XCTUnwrap(requests("/api/parse-kmong").first)
        XCTAssertEqual(req.httpMethod, "POST")
        let body = try XCTUnwrap(StubProtocol.bodyJSON(req))
        XCTAssertEqual(body["chatId"] as? String, "manual_1")
        XCTAssertEqual(body["rawText"] as? String, "가\n나")
        XCTAssertEqual(body["mode"] as? String, "append")
    }

    func testRestoreReplaceDropsOldMessagesOnScreen() async throws {
        let room = Room(id: "manual_1", display_name: "가", category: nil, member_count: 1, unread_count: 0,
                        last_message_at: nil, last_message_preview: nil)
        func entry(_ id: String, _ ts: String) -> String {
            #"{"id":"\#(id)","sender_name":"가","text":"가","is_from_me":false,"timestamp":"\#(ts)","type":"text"}"#
        }
        var replaced = false
        StubProtocol.handler = { req in
            if req.url?.path == "/api/parse-kmong" { replaced = true; return (200, Data(#"{"count":1}"#.utf8)) }
            let msgs = replaced ? [entry("n1", "2026-12-03T00:00:00.000Z")]
                : [entry("o1", "2026-12-01T00:00:00.000Z"), entry("o2", "2026-12-02T00:00:00.000Z")]
            return (200, Data(#"{"messages":[\#(msgs.joined(separator: ","))],"hasMore":false}"#.utf8))
        }
        let store = makeStore()
        await store.loadMessages(room: room)
        XCTAssertEqual(store.entries.map(\.id), ["o1", "o2"])
        _ = try await store.restoreChat(room: room, rawText: "가", mode: "replace")
        XCTAssertEqual(store.entries.map(\.id), ["n1"], "교체 뒤에는 옛 메시지가 남지 않는다")
        XCTAssertEqual(StubProtocol.bodyJSON(try XCTUnwrap(requests("/api/parse-kmong").first))?["mode"] as? String, "replace")
    }

    // MARK: 웹 페이지 (데스크 WorkspacePage)

    func testWebPageURLsAndAdminOnly() {
        let base = "https://example.test"
        XCTAssertEqual(WorkspaceWebPage.requests.url(baseURL: base)?.absoluteString, "https://example.test/requests")
        XCTAssertEqual(WorkspaceWebPage.account.url(baseURL: base)?.absoluteString, "https://example.test/account")
        XCTAssertEqual(WorkspaceWebPage.admin.url(baseURL: base)?.absoluteString, "https://example.test/admin")
        XCTAssertEqual(WorkspaceWebPage.allCases.filter(\.adminOnly), [.admin])
    }

    func testWebNavigationPolicy() {
        let base = "https://example.test"
        XCTAssertEqual(WebNavigation.decide(URL(string: "https://example.test/requests?x=1"), baseURL: base), .allow)
        XCTAssertEqual(WebNavigation.decide(URL(string: "https://other.test/requests"), baseURL: base), .cancel)
        XCTAssertEqual(WebNavigation.decide(URL(string: "http://example.test/requests"), baseURL: base), .cancel, "scheme 다르면 막는다")
        XCTAssertEqual(WebNavigation.decide(URL(string: "https://example.test:8443/requests"), baseURL: base), .cancel, "port 다르면 막는다")
        XCTAssertEqual(WebNavigation.decide(URL(string: "https://example.test/?chat=123"), baseURL: base), .openRoom("123"))
        XCTAssertEqual(WebNavigation.decide(URL(string: "https://example.test/"), baseURL: base), .openRoom(nil))
        XCTAssertEqual(WebNavigation.decide(nil, baseURL: base), .cancel)
    }

    func testSessionCookiesOnlyTeamSessionForHost() {
        let storage = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: "DeskExtrasTests.cookies")
        for c in storage.cookies ?? [] { storage.deleteCookie(c) }
        let make = { (name: String, domain: String) in
            HTTPCookie(properties: [.name: name, .value: "가", .domain: domain, .path: "/", .secure: "TRUE"])!
        }
        storage.setCookie(make("kakao_team_session", "example.test"))
        storage.setCookie(make("other", "example.test"))
        storage.setCookie(make("kakao_team_session", "other.test"))
        let cookies = WorkspacePageSheet.sessionCookies(baseURL: "https://example.test", storage: storage)
        XCTAssertEqual(cookies.map(\.name), ["kakao_team_session"])
        XCTAssertEqual(cookies.first?.domain, "example.test")
        for c in storage.cookies ?? [] { storage.deleteCookie(c) }
    }

    // MARK: 서버 상태

    func testServerStateFromErrors() {
        XCTAssertEqual(ServerState.from(URLError(.notConnectedToInternet)), .disconnected)
        XCTAssertEqual(ServerState.from(APIError.server(502, "가")), .disconnected)
        XCTAssertEqual(ServerState.from(APIError.server(404, "가")), .connected, "4xx 는 서버에 닿은 것")
        XCTAssertEqual(ServerState.from(APIError.unauthorized), .connected)
        XCTAssertEqual(ServerState.connected.statusText, "맥 서버 연결됨")
    }

    func testPingServerConnectedThenRooms() async {
        StubProtocol.handler = { req in
            req.url?.path == "/api/chats" ? (200, Data("[]".utf8)) : (200, Data(#"{"user":null}"#.utf8))
        }
        let store = makeStore()
        await store.pingServer()
        XCTAssertEqual(store.serverState, .connected)
        XCTAssertEqual(StubProtocol.requests.map { $0.url?.path }, ["/api/auth/me", "/api/chats"])
        XCTAssertEqual(store.toast?.message, "맥 서버 연결됨")
    }

    func testPingServerNetworkFailureIsDisconnected() async {
        StubProtocol.failure = { _ in URLError(.timedOut) }
        let store = makeStore()
        await store.pingServer()
        XCTAssertEqual(store.serverState, .disconnected)
        XCTAssertNotNil(store.user, "네트워크 오류로는 로그아웃하지 않는다")
        XCTAssertEqual(store.toast?.style, .error)
    }
}
