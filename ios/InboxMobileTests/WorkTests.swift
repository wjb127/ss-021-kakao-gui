import XCTest
@testable import InboxMobile

/// 3번 묶음: 정보 패널(할 일·메모·자동 처리) · 방 메뉴(분류·단계·수동 대화) · 보드 · 할 일 · 통합 검색 · 탭 이동.
/// 모두 StubProtocol 로만 확인한다 (실서버 상태를 바꾸는 요청 없음)
@MainActor
final class WorkTests: XCTestCase {
    private func makeStore() -> MobileStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "WorkTests")!
        defaults.removePersistentDomain(forName: "WorkTests")
        let api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
        return MobileStore(api: api)
    }

    override func setUp() { StubProtocol.reset() }
    override func tearDown() { StubProtocol.reset() }

    private func room(_ id: String, stage: String = "new", revision: Int = 0, position: Double? = nil,
                      category: String? = "client", last: String? = nil) -> Room {
        Room(id: id, display_name: "가", category: category, member_count: 2, unread_count: 0,
             last_message_at: last, last_message_preview: nil,
             board: Board(stage: stage, revision: revision, position: position))
    }

    private func roomsJSON(_ ids: [String]) -> Data {
        let list = ids.map {
            #"{"id":"\#($0)","display_name":"가","category":"client","member_count":2,"unread_count":0,"last_message_at":null,"last_message_preview":null,"board":{"stage":"new","revision":1,"position":0}}"#
        }.joined(separator: ",")
        return Data("[\(list)]".utf8)
    }

    private func requests(_ path: String) -> [URLRequest] {
        StubProtocol.requests.filter { $0.url?.path == path }
    }

    // MARK: 할 일 (GET/POST /api/work)

    func testLoadWorkPathAndDecode() async throws {
        StubProtocol.handler = { _ in
            (200, Data(#"{"work":{"revision":3,"assigneeId":"u1","nextContact":"","deadline":"2026-12-20","waitingFor":"나","items":[{"id":"i1","title":"가","done":false,"sourceId":null},{"id":"i2","title":"나","done":true,"sourceId":"m9"}]},"board":{"stage":"new","revision":0,"position":null},"assignees":[{"id":"u1","name":"가"}]}"#.utf8))
        }
        let resp = try await makeStore().loadWork(chatId: "a+b c")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.absoluteString, "https://example.test/api/work?chatId=a%2Bb%20c")
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(resp.work.revision, 3)
        XCTAssertEqual(resp.work.deadline, "2026-12-20")
        XCTAssertEqual(resp.work.items.map(\.sourceId), [nil, "m9"])
    }

    func testSaveWorkSendsRevisionMetaAndNullSource() async throws {
        StubProtocol.handler = { _ in
            (200, Data(#"{"work":{"revision":4,"assigneeId":"u1","nextContact":"2026-12-19","deadline":"","waitingFor":"나","items":[]}}"#.utf8))
        }
        let work = ChatWork(revision: 3, assigneeId: "u1", nextContact: "2026-12-19", deadline: "", waitingFor: "나",
                            items: [WorkItem(id: "i1", title: "가", done: true, sourceId: nil),
                                    WorkItem(id: "i2", title: "나", done: false, sourceId: "m1")])
        let saved = try await makeStore().saveWork(chatId: "c1", work: work)
        XCTAssertEqual(saved.revision, 4, "서버가 준 새 revision 을 쓴다")

        let req = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(req.url?.path, "/api/work")
        XCTAssertEqual(req.httpMethod, "POST")
        let body = try XCTUnwrap(StubProtocol.bodyJSON(req))
        XCTAssertEqual(body["chatId"] as? String, "c1")
        let w = try XCTUnwrap(body["work"] as? [String: Any])
        XCTAssertEqual(w["revision"] as? Int, 3)
        XCTAssertEqual(w["assigneeId"] as? String, "u1")
        XCTAssertEqual(w["nextContact"] as? String, "2026-12-19")
        XCTAssertEqual(w["deadline"] as? String, "")
        XCTAssertEqual(w["waitingFor"] as? String, "나")
        let items = try XCTUnwrap(w["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        // 서버는 sourceId 키가 빠지면 400 이다. 연결 없음은 null 로 꼭 보낸다
        XCTAssertTrue(items[0].keys.contains("sourceId"))
        XCTAssertTrue(items[0]["sourceId"] is NSNull)
        XCTAssertEqual(items[0]["done"] as? Bool, true)
        XCTAssertEqual(items[1]["sourceId"] as? String, "m1")
    }

    func testSaveWorkConflictThrowsServerMessage() async {
        StubProtocol.handler = { _ in (409, Data(#"{"error":"다른 변경이 있어요."}"#.utf8)) }
        do {
            _ = try await makeStore().saveWork(chatId: "c1", work: ChatWork())
            XCTFail("409 는 실패해야 한다")
        } catch {
            XCTAssertEqual(error.localizedDescription, "다른 변경이 있어요.")
        }
    }

    // MARK: 고객 메모 (1초 디바운스)

    func testMemoPathsAndDecode() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"content":null}"#.utf8)) }
        let store = makeStore()
        let text = try await store.loadMemo(chatId: "a+b")
        XCTAssertEqual(text, "")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.absoluteString, "https://example.test/api/memo?chatId=a%2Bb")
    }

    func testMemoAutosaverSavesOnceAfterDebounce() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
        let store = makeStore()
        let saver = MemoAutosaver { try await store.saveMemo(chatId: $0, content: $1) }
        saver.delay = .milliseconds(80)
        saver.loaded("가")
        // 불러온 값을 화면에 넣을 때 생기는 변경은 저장하지 않는다
        saver.changed(chatId: "c1", text: "가")
        XCTAssertEqual(saver.label, "")
        saver.changed(chatId: "c1", text: "나")
        saver.changed(chatId: "c1", text: "나다")
        saver.changed(chatId: "c1", text: "나다라")
        XCTAssertEqual(saver.label, "저장 대기…")
        try await Task.sleep(for: .milliseconds(400))
        let posts = requests("/api/memo")
        XCTAssertEqual(posts.count, 1, "연속 입력은 마지막 값으로 한 번만 저장")
        let body = try XCTUnwrap(StubProtocol.bodyJSON(posts[0]))
        XCTAssertEqual(body["chatId"] as? String, "c1")
        XCTAssertEqual(body["content"] as? String, "나다라")
        XCTAssertEqual(saver.label, "저장됨")
    }

    func testMemoAutosaverFlushSavesWithoutWaiting() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
        let store = makeStore()
        let saver = MemoAutosaver { try await store.saveMemo(chatId: $0, content: $1) }
        saver.delay = .seconds(30)
        saver.loaded("")
        saver.changed(chatId: "c1", text: "가")
        saver.flush()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(requests("/api/memo").count, 1, "시트를 닫을 때 마지막 입력을 바로 저장")
        // 저장된 값과 같으면 다시 저장하지 않는다
        saver.flush()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(requests("/api/memo").count, 1)
    }

    func testMemoAutosaverFlushFinishesAfterRelease() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
        let store = makeStore()
        do {
            // 시트가 닫히며 저장기가 풀려도 마지막 입력은 저장돼야 한다
            let saver = MemoAutosaver { try await store.saveMemo(chatId: $0, content: $1) }
            saver.delay = .seconds(30)
            saver.loaded("")
            saver.changed(chatId: "c1", text: "가")
            saver.flush()
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(requests("/api/memo").count, 1)
    }

    func testMemoAutosaverFailureLabel() async throws {
        StubProtocol.handler = { _ in (500, Data(#"{"error":"가"}"#.utf8)) }
        let store = makeStore()
        let saver = MemoAutosaver { try await store.saveMemo(chatId: $0, content: $1) }
        saver.delay = .milliseconds(20)
        saver.loaded("")
        saver.changed(chatId: "c1", text: "가")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(saver.label, "저장 실패")
    }

    // MARK: 단계 이동 · 순서 (POST /api/board)

    func testMoveStageSendsLatestRevisionWithoutOrder() async throws {
        StubProtocol.handler = { req in
            req.url?.path == "/api/chats" ? (200, self.roomsJSON(["c1"])) : (200, Data(#"{"stage":"progress","revision":5}"#.utf8))
        }
        let store = makeStore()
        await store.moveStage(room("c1", revision: 4), to: .progress)
        let post = try XCTUnwrap(requests("/api/board").first)
        XCTAssertEqual(post.httpMethod, "POST")
        let body = try XCTUnwrap(StubProtocol.bodyJSON(post))
        XCTAssertEqual(body["chatId"] as? String, "c1")
        XCTAssertEqual(body["stage"] as? String, "progress")
        XCTAssertEqual(body["revision"] as? Int, 4)
        XCTAssertNil(body["order"])
        XCTAssertEqual(requests("/api/chats").count, 1, "이동 뒤 목록을 다시 받는다")
    }

    func testMoveStageConflictKeepsIssueAfterReload() async {
        StubProtocol.handler = { req in
            req.url?.path == "/api/chats" ? (200, self.roomsJSON(["c1"])) : (409, Data(#"{"error":"새 메시지 또는 다른 변경이 있어요."}"#.utf8))
        }
        let store = makeStore()
        await store.moveStage(room("c1"), to: .answered)
        XCTAssertEqual(store.issue, "새 메시지 또는 다른 변경이 있어요.", "목록을 다시 받은 뒤에도 오류가 남아야 한다")
    }

    func testBoardOrderUpAndDown() throws {
        let a = room("A", position: 1), b = room("B", revision: 2, position: 2), c = room("C", revision: 7, position: 3)
        let other = room("X", stage: "progress", position: 1)
        let all = [c, other, a, b]
        // C 를 B 위로
        let up = try XCTUnwrap(BoardOrder.order(all: all, admin: true, moving: c, stage: .new, target: b, after: false))
        XCTAssertEqual(up.map(\.id), ["A", "C", "B"])
        // A 를 B 아래로
        let down = try XCTUnwrap(BoardOrder.order(all: all, admin: true, moving: a, stage: .new, target: b, after: true))
        XCTAssertEqual(down.map(\.id), ["B", "A", "C"])
        // 다른 단계 카드는 대상이 될 수 없다
        XCTAssertNil(BoardOrder.order(all: all, admin: true, moving: a, stage: .new, target: other, after: false))

        let body = BoardOrder.body(room: c, stage: .new, order: up)
        XCTAssertEqual(body["revision"] as? Int, 7)
        let order = try XCTUnwrap(body["order"] as? [[String: Any]])
        XCTAssertEqual(order.map { $0["id"] as? String }, ["A", "C", "B"])
        XCTAssertEqual(order.map { $0["revision"] as? Int }, [0, 7, 2])
    }

    func testBoardOrderLeavesOutRoomsNotOnBoard() throws {
        let a = room("A", position: 1), b = room("B", position: 2)
        // 관리자 보드에 안 보이는 잡담 방 · 단계 없는(=응대필요로 읽히는) 미분류 방
        let casual = room("Z", position: 0, category: "casual")
        let bare = Room(id: "Y", display_name: "나", category: nil, member_count: 2, unread_count: 0,
                        last_message_at: nil, last_message_preview: nil)
        let order = try XCTUnwrap(BoardOrder.order(all: [casual, a, bare, b], admin: true, moving: b, stage: .new, target: a, after: false))
        XCTAssertEqual(order.map(\.id), ["B", "A"], "보드 밖 방은 순서에 넣지 않는다")
        // 팀원 보드는 볼 수 있는 방 전부라 섞인다 (데스크와 같은 보드 범위)
        let member = try XCTUnwrap(BoardOrder.order(all: [casual, a, b], admin: false, moving: b, stage: .new, target: a, after: false))
        XCTAssertEqual(Set(member.map(\.id)), ["Z", "A", "B"])
    }

    func testBoardColumnSortsByPositionThenRecentAndFiltersClient() {
        let r1 = room("1", position: 0, last: "2026-12-10T00:00:00Z")
        let r2 = room("2", position: 0, last: "2026-12-12T00:00:00Z")
        let r3 = room("3", position: -1, last: "2026-12-01T00:00:00Z")
        let casual = room("4", position: 0, category: "casual")
        XCTAssertEqual(BoardOrder.column([r1, r2, r3, casual], stage: .new, admin: true).map(\.id), ["3", "2", "1"])
        XCTAssertEqual(BoardOrder.column([r1, casual], stage: .new, admin: false).map(\.id).sorted(), ["1", "4"], "팀원은 볼 수 있는 방 전부")
    }

    func testMoveStageWithOrderPostsWholeOrder() async throws {
        StubProtocol.handler = { req in
            req.url?.path == "/api/chats" ? (200, self.roomsJSON(["A", "B"])) : (200, Data("{}".utf8))
        }
        let store = makeStore()
        let a = room("A", revision: 1, position: 1), b = room("B", revision: 2, position: 2)
        let order = try XCTUnwrap(BoardOrder.order(all: [a, b], admin: true, moving: b, stage: .new, target: a, after: false))
        await store.moveStage(b, to: .new, order: order)
        let body = try XCTUnwrap(StubProtocol.bodyJSON(try XCTUnwrap(requests("/api/board").first)))
        XCTAssertEqual(body["revision"] as? Int, 2)
        let sent = try XCTUnwrap(body["order"] as? [[String: Any]])
        XCTAssertEqual(sent.map { $0["id"] as? String }, ["B", "A"])
    }

    // MARK: 분류 · 수동 대화

    func testCategorizeSendsNullToClear() async throws {
        StubProtocol.handler = { req in
            req.url?.path == "/api/chats" ? (200, self.roomsJSON([])) : (200, Data(#"{"ok":true}"#.utf8))
        }
        let store = makeStore()
        await store.setCategory("c1", category: nil)
        let clear = try XCTUnwrap(StubProtocol.bodyJSON(try XCTUnwrap(requests("/api/categorize").first)))
        XCTAssertEqual(clear["chatId"] as? String, "c1")
        XCTAssertTrue(clear["category"] is NSNull)
        XCTAssertEqual(store.toast?.message, "분류 해제됨")

        await store.setCategory("c1", category: "casual")
        let set = try XCTUnwrap(StubProtocol.bodyJSON(try XCTUnwrap(requests("/api/categorize").last)))
        XCTAssertEqual(set["category"] as? String, "casual")
        XCTAssertEqual(store.toast?.message, "분류 변경됨")
    }

    func testCreateManualChatOpensNewRoom() async throws {
        StubProtocol.handler = { req in
            req.url?.path == "/api/chats" ? (200, self.roomsJSON(["manual_9"])) : (200, Data(#"{"id":"manual_9"}"#.utf8))
        }
        let store = makeStore()
        // 목록은 로그인 상태에서만 넣는다
        store.user = Identity.User(id: "u", username: nil, displayName: nil, role: "admin")
        store.selectedTab = .board
        await store.createManualChat("  가  ")
        let post = try XCTUnwrap(requests("/api/manual-chat").first)
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(StubProtocol.bodyJSON(post)?["displayName"] as? String, "가")
        XCTAssertEqual(store.inboxPath.map(\.id), ["manual_9"])
        XCTAssertEqual(store.selectedTab, .inbox)
        XCTAssertEqual(store.toast?.message, "새 대화를 만들었습니다")
    }

    func testDeleteManualChatUsesDeleteMethod() async throws {
        StubProtocol.handler = { req in
            req.url?.path == "/api/chats" ? (200, self.roomsJSON([])) : (200, Data(#"{"ok":true}"#.utf8))
        }
        let store = makeStore()
        store.inboxPath = [room("manual_1")]
        await store.deleteManualChat("manual_1")
        let req = try XCTUnwrap(requests("/api/manual-chat").first)
        XCTAssertEqual(req.httpMethod, "DELETE")
        XCTAssertEqual(StubProtocol.bodyJSON(req)?["chatId"] as? String, "manual_1")
        XCTAssertTrue(store.inboxPath.isEmpty, "지운 방 대화창은 닫는다")

        // 카톡 방은 지우지 않는다
        StubProtocol.requests.removeAll()
        await store.deleteManualChat("123")
        XCTAssertTrue(requests("/api/manual-chat").isEmpty)
    }

    // MARK: 할 일 탭 · 통합 검색

    func testTasksDecodeAndFilter() async throws {
        StubProtocol.handler = { _ in
            (200, Data(#"{"today":"2026-12-15","tasks":[{"id":"t1","chatId":"c1","chatName":"가","title":"가","kind":"item","date":"","overdue":false,"assigneeId":"u1","assigneeName":"가","stage":"new"},{"id":"t2","chatId":"c2","chatName":"나","title":"나","date":"2026-12-14","overdue":true,"assigneeId":"u2","assigneeName":"나","stage":"payment"},{"id":"t3","chatId":"c3","chatName":"다","title":"다","date":"2026-12-15","assigneeId":null,"assigneeName":"담당 미지정","stage":"progress"}]}"#.utf8))
        }
        let resp = try await makeStore().loadTasks()
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/tasks")
        XCTAssertEqual(resp.today, "2026-12-15")
        XCTAssertEqual(resp.tasks.count, 3)
        XCTAssertEqual(TaskAgenda.filter(resp.tasks, mode: .mine, userId: "u1").map(\.id), ["t1"])
        XCTAssertEqual(TaskAgenda.filter(resp.tasks, mode: .overdue, userId: nil).map(\.id), ["t2"])
        XCTAssertEqual(resp.tasks.filter { TaskAgenda.isDue($0, today: resp.today) }.map(\.id), ["t2", "t3"])
    }

    func testGlobalSearchPathAndDecode() async throws {
        StubProtocol.handler = { _ in
            (200, Data(#"{"query":"가+나","error":null,"messages":[{"id":"m1","chatId":"c1","text":"가","snippet":"가","isFromMe":false,"senderName":"나","timestamp":"2026-12-13T09:00:00+09:00","type":"text"}],"memos":[{"chatId":"c2","snippet":"가","updatedAt":"2026-12-13"}],"requests":[{"id":"r1","chatId":"c3","title":"가","kind":"fix","status":"open","createdAt":"2026-12-13"}],"truncated":true}"#.utf8))
        }
        let resp = try await makeStore().globalSearch("가+나")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.absoluteString, "https://example.test/api/search?q=%EA%B0%80%2B%EB%82%98")
        XCTAssertEqual(resp.messages.first?.chatId, "c1")
        XCTAssertEqual(resp.memos.first?.id, "c2")
        XCTAssertEqual(resp.requests.first?.id, "r1")
        XCTAssertEqual(resp.truncated, true)
    }

    // MARK: 탭 사이 이동

    func testOpenRoomSwitchesTabPushesRoomAndQueuesJumpOnce() async {
        let store = makeStore()
        store.rooms = [room("c1"), room("c2")]
        store.selectedTab = .search
        await store.openRoom("c2", messageId: "m5")
        XCTAssertEqual(store.selectedTab, .inbox)
        XCTAssertEqual(store.inboxPath.map(\.id), ["c2"])
        XCTAssertNil(store.takeJump(for: "c1"), "다른 방 대화창은 가져가지 않는다")
        XCTAssertEqual(store.takeJump(for: "c2"), "m5")
        XCTAssertNil(store.takeJump(for: "c2"), "이동 요청은 한 번만 쓴다")
        XCTAssertTrue(StubProtocol.requests.isEmpty, "목록에 있으면 다시 받지 않는다")
    }

    func testOpenRoomUnknownChatShowsToastAndStays() async {
        StubProtocol.handler = { _ in (200, self.roomsJSON(["c1"])) }
        let store = makeStore()
        store.selectedTab = .tasks
        await store.openRoom("zz")
        XCTAssertEqual(requests("/api/chats").count, 1, "없으면 목록을 한 번 새로 받아 본다")
        XCTAssertEqual(store.selectedTab, .tasks)
        XCTAssertTrue(store.inboxPath.isEmpty)
        XCTAssertEqual(store.toast?.message, "대화방을 찾지 못했습니다")
    }

    // MARK: 자동 처리

    func testAutoBodyAddsRoomNameOnlyForRunNow() {
        let run = WorkPaths.autoBody(chatId: "c1", change: ["action": "run_now"], roomName: "가")
        XCTAssertEqual(run["roomName"] as? String, "가")
        XCTAssertEqual(run["chatId"] as? String, "c1")
        let toggle = WorkPaths.autoBody(chatId: "c1", change: ["enabled": true], roomName: "가")
        XCTAssertNil(toggle["roomName"])
        XCTAssertEqual(toggle["enabled"] as? Bool, true)
    }

    func testUpdateAutoPostsAndDecodesActionResult() async throws {
        StubProtocol.handler = { _ in
            (200, Data(#"{"enabled":true,"deploy":false,"replyOnly":false,"master":true,"projectPaths":["/가"],"status":{"waitSec":120,"lastTickAt":null,"running":false,"session":"idle","queue":null,"log":[]},"actionResult":{"ok":true,"message":"대기 중인 처리를 취소했어요."}}"#.utf8))
        }
        let next = try await makeStore().updateAuto(room: room("c1"), ["action": "cancel"])
        let req = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(req.url?.path, "/api/auto-dispatch")
        XCTAssertEqual(req.timeoutInterval, 60)
        let body = try XCTUnwrap(StubProtocol.bodyJSON(req))
        XCTAssertEqual(body["action"] as? String, "cancel")
        XCTAssertNil(body["roomName"])
        XCTAssertEqual(next.actionResult?.message, "대기 중인 처리를 취소했어요.")
        XCTAssertEqual(next.status?.session, "idle")
    }

    func testMappingPromptPathEncodesNameAndDecodes() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"paths":[],"prompt":"가"}"#.utf8)) }
        let r = Room(id: "a+b", display_name: "가 나", category: "client", member_count: 2, unread_count: 0,
                     last_message_at: nil, last_message_preview: nil)
        let prompt = try await makeStore().mappingPrompt(room: r)
        XCTAssertEqual(prompt, "가")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.absoluteString,
                       "https://example.test/api/project-mapping?chatId=a%2Bb&prompt=1&name=%EA%B0%80%20%EB%82%98")
    }

    func testAutoStatusDecodesAndHeadline() throws {
        let json = #"{"enabled":true,"deploy":false,"master":true,"projectPaths":["/가"],"status":{"waitSec":120,"lastTickAt":"2026-12-15T00:00:00.000Z","running":false,"session":"busy","queue":{"firstSeenAt":"2026-12-15T00:00:00.000Z","dueAt":"2026-12-15T00:02:00.000Z","attempts":0,"spawnedAt":null,"busyNoticed":false},"log":[{"at":"2026-12-15T00:00:00.000Z","outcome":"sent_st","label":"가","detail":""}]}}"#
        let s = try JSONDecoder().decode(AutoState.self, from: Data(json.utf8))
        let st = try XCTUnwrap(s.status)
        XCTAssertEqual(st.log.count, 1)
        let start = try XCTUnwrap(DateText.parse("2026-12-15T00:00:00.000Z"))
        XCTAssertEqual(AutoStatusText.headline(st, now: start.addingTimeInterval(55)), "1분 05초 뒤 처리")
        XCTAssertEqual(AutoStatusText.headline(st, now: start.addingTimeInterval(200)), "세션 작업 끝나길 기다리는 중 (끝나면 후속까지 합쳐 넣음)")
        XCTAssertEqual(AutoStatusText.detail(st, now: start.addingTimeInterval(9)), "세션 일하는 중 · 모으는 시간 2분 · 워커 확인 9초 전")
    }

    func testAutoStateSurvivesBadStatusShape() throws {
        let json = #"{"enabled":false,"deploy":false,"master":false,"projectPaths":[],"status":{"waitSec":"x"}}"#
        let s = try JSONDecoder().decode(AutoState.self, from: Data(json.utf8))
        XCTAssertNil(s.status, "상태 모양이 어긋나도 토글 상태는 읽힌다")
        XCTAssertFalse(s.enabled)
    }
}
