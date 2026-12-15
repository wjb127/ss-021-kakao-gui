import XCTest
@testable import InboxMobile

/// 최종 검토 반영: 메모 새로고침 경쟁 · 자동 사진 작업 정리 · 방 떠나기 · 실패한 받기 자동 재시도 막기 ·
/// 방 목록 늦은 응답 · 방 목록 파생값 캐시 (전부 가짜 서버 StubProtocol 또는 가짜 클로저)
@MainActor
final class ReviewFixTests: XCTestCase {
    private var cacheDir: URL!

    override func setUp() {
        StubProtocol.reset()
        cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewFixTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        StubProtocol.reset()
        try? FileManager.default.removeItem(at: cacheDir)
    }

    private func makeStore() -> MobileStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "ReviewFixTests")!
        defaults.removePersistentDomain(forName: "ReviewFixTests")
        let api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
        return MobileStore(api: api, attachments: AttachmentLoader(api: api, directory: cacheDir))
    }

    private let admin = Identity.User(id: "u", username: nil, displayName: nil, role: "admin")

    private func room(_ id: String = "1", category: String? = "client", unread: Int = 0, stage: String? = nil,
                      position: Double? = nil, last: String? = nil) -> Room {
        Room(id: id, display_name: "가", category: category, member_count: 2, unread_count: unread,
             last_message_at: last, last_message_preview: nil,
             board: stage.map { Board(stage: $0, revision: 1, position: position) })
    }

    private func photo(_ id: String, downloaded: String? = nil) -> Entry {
        var e = Entry(id: id, sender_id: nil, sender_name: "가", text: "사진", is_from_me: false,
                      timestamp: "2026-12-13T09:00:00+09:00", type: "photo")
        e.attachment = Entry.Attachment(name: nil, url: "https://cdn.test/a.jpg", imageUrls: nil,
                                        thumbnailUrl: nil, thumbnailUrls: nil, mt: "image/jpeg")
        e.localFilePath = downloaded
        return e
    }

    private static let photoPage = Data(#"{"messages":[{"id":"m1","sender_id":null,"sender_name":"가","text":"사진","is_from_me":false,"timestamp":"2026-12-13T09:00:00+09:00","type":"photo","attachment":{"url":"https://cdn.test/a.jpg"}}],"hasMore":false}"#.utf8)
    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

    private func count(_ method: String, _ path: String) -> Int {
        StubProtocol.requests.filter { $0.httpMethod == method && $0.url?.path == path }.count
    }

    // MARK: 1. 메모 새로고침 경쟁

    /// 호출 순서를 적는 상자 (클로저가 같이 쓴다)
    private final class Log {
        var items: [String] = []
        var serverMemo = "가"
        var failSave = false
    }

    private func makeSaver(_ log: Log, saveDelay: Duration = .milliseconds(50)) -> MemoAutosaver {
        MemoAutosaver { _, text in
            log.items.append("save:\(text)")
            try await Task.sleep(for: saveDelay)
            if log.failSave { throw APIError.server(500, "가") }
            log.serverMemo = text
        }
    }

    func testMemoReloadWaitsForPendingSaveThenLoadsAndDoesNotResave() async throws {
        let log = Log()
        let saver = makeSaver(log)
        saver.delay = .seconds(30)
        saver.loaded("가")
        saver.changed(chatId: "c1", text: "나")
        var text = "나"
        let loaded = try await saver.reload(current: { text }) {
            log.items.append("get")
            return log.serverMemo
        }
        XCTAssertEqual(log.items, ["save:나", "get"], "대기 중인 저장이 끝난 뒤에 서버 값을 받는다")
        XCTAssertEqual(loaded, "나")

        // 화면이 받은 값을 넣으며 생기는 onChange 는 저장하지 않는다
        text = loaded ?? text
        saver.delay = .milliseconds(10)
        saver.changed(chatId: "c1", text: text)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(log.items, ["save:나", "get"])
        XCTAssertEqual(saver.label, "")
    }

    func testMemoReloadWaitsForSaveAlreadyInFlight() async throws {
        let log = Log()
        let saver = makeSaver(log, saveDelay: .milliseconds(150))
        saver.delay = .milliseconds(1)
        saver.loaded("가")
        saver.changed(chatId: "c1", text: "나")
        // 타이머가 끝나 저장이 서버로 가는 중
        for _ in 0..<100 where log.items.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(log.items, ["save:나"])
        let loaded = try await saver.reload(current: { "나" }) {
            log.items.append("get:\(log.serverMemo)")
            return log.serverMemo
        }
        XCTAssertEqual(log.items, ["save:나", "get:나"], "보내는 중인 저장이 끝난 뒤 받는다 (옛 값을 받지 않음)")
        XCTAssertEqual(loaded, "나")
    }

    func testMemoReloadKeepsTextWhenSaveFailed() async throws {
        let log = Log()
        log.failSave = true
        let saver = makeSaver(log)
        saver.delay = .seconds(30)
        saver.loaded("가")
        saver.changed(chatId: "c1", text: "나")
        let loaded = try await saver.reload(current: { "나" }) {
            log.items.append("get")
            return log.serverMemo
        }
        XCTAssertNil(loaded, "저장이 실패했으면 사용자 글을 서버 값으로 덮지 않는다")
        XCTAssertEqual(log.items, ["save:나"])
        XCTAssertEqual(saver.label, "저장 실패")
    }

    func testMemoReloadSkipsWhenTypedWhileLoading() async throws {
        let log = Log()
        let saver = makeSaver(log)
        saver.loaded("가")
        var text = "가"
        let loaded = try await saver.reload(current: { text }) {
            text = "가나"
            return "다"
        }
        XCTAssertNil(loaded, "받는 사이 새로 입력했으면 편집칸을 덮지 않는다")
    }

    // MARK: 2·3. 자동 사진 받기 정리 · 방 떠나기

    func testCancelledAutoPhotoTaskDoesNotClearNewerTask() async throws {
        let store = makeStore()
        let r = room()
        StubProtocol.handler = { req in
            if req.url?.path == ChatPaths.downloadPath {
                Thread.sleep(forTimeInterval: 0.3)
                return (200, Data(#"{"path":"/x/m1.jpg","paths":["/x/m1.jpg"]}"#.utf8))
            }
            return (200, Self.photoPage)
        }
        store.user = admin
        await store.loadMessages(room: r)
        store.startAutoPhotoDownload(room: r)
        let first = try XCTUnwrap(store.autoPhotoTask)
        // 방을 떠났다가 바로 다시 들어온 상황: 이전 작업은 취소되고 새 작업이 시작된다
        store.leaveRoom(r.id)
        XCTAssertNil(store.autoPhotoTask)
        store.startAutoPhotoDownload(room: r)
        let second = try XCTUnwrap(store.autoPhotoTask)
        await first.value
        XCTAssertEqual(store.autoPhotoTask, second, "취소된 이전 작업이 끝나며 새 작업 표시를 지우지 않는다")
        // 표시가 남아 있으니 같은 방으로 다시 불러도 두 번째 작업을 만들지 않는다
        store.startAutoPhotoDownload(room: r)
        XCTAssertEqual(store.autoPhotoTask, second)
        await second.value
        XCTAssertNil(store.autoPhotoTask, "자기 작업이 끝나면 비운다")
        XCTAssertEqual(count("POST", ChatPaths.downloadPath), 1, "중복 받기 없음")
        XCTAssertEqual(store.entries.first?.localFilePath, "/x/m1.jpg")
    }

    func testLeaveRoomStopsSyncPollOnlyForThatRoom() async throws {
        let store = makeStore()
        store.syncPollInterval = .milliseconds(20)
        StubProtocol.handler = { _ in (200, Data(#"{"messages":[],"hasMore":false,"syncPending":true}"#.utf8)) }
        await store.loadMessages(room: room("1"))
        // 다른 방의 늦은 onDisappear 는 이 방 재조회를 멈추지 않는다
        store.leaveRoom("2")
        for _ in 0..<100 where StubProtocol.requests.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThanOrEqual(StubProtocol.requests.count, 3)

        store.leaveRoom("1")
        let after = StubProtocol.requests.count
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(StubProtocol.requests.count, after, "방을 떠나면 동기화 대기 재조회를 멈춘다")
    }

    // MARK: 4. 실패한 받기는 자동으로 다시 시키지 않는다

    func testThumbnailDoesNotRepeatFailedDownloadUntilUserAsks() async throws {
        let store = makeStore()
        let loader = store.attachments
        var serverReady = false
        StubProtocol.handler = { req in
            if req.url?.path == ChatPaths.downloadPath {
                return serverReady ? (200, Data(#"{"path":"/x/m1.jpg"}"#.utf8)) : (500, Data(#"{"error":"가"}"#.utf8))
            }
            return serverReady ? (200, Self.jpeg) : (404, Data("{}".utf8))
        }
        let entry = photo("m1", downloaded: "/x/m1.jpg")
        _ = try? await loader.thumbnails(chatId: "1", entry: entry)
        XCTAssertEqual(count("POST", ChatPaths.downloadPath), 1)
        XCTAssertTrue(loader.autoDownloadFailed(chatId: "1", messageId: "m1"))

        // 말풍선이 다시 나와 썸네일을 또 불러도 받기를 다시 시키지 않는다
        do {
            _ = try await loader.thumbnails(chatId: "1", entry: entry)
            XCTFail("실패로 끝나야 한다")
        } catch {
            XCTAssertEqual(error as? AttachmentLoader.LoadError, .autoFailed)
        }
        XCTAssertEqual(count("POST", ChatPaths.downloadPath), 1)

        // 사용자가 '다시 다운로드'를 누르면 다시 시키고, 성공하면 실패 표시를 지운다
        serverReady = true
        _ = try await loader.download(chatId: "1", messageId: "m1")
        XCTAssertEqual(count("POST", ChatPaths.downloadPath), 2)
        XCTAssertFalse(loader.autoDownloadFailed(chatId: "1", messageId: "m1"))
        let thumbs = try await loader.thumbnails(chatId: "1", entry: entry)
        XCTAssertEqual(thumbs.total, 1)
    }

    func testStill404AfterDownloadIsRememberedAsFailed() async throws {
        let store = makeStore()
        StubProtocol.handler = { req in
            req.url?.path == ChatPaths.downloadPath ? (200, Data(#"{"path":"/x/a.jpg"}"#.utf8)) : (404, Data("{}".utf8))
        }
        let entry = photo("m1", downloaded: "/x/a.jpg")
        _ = try? await store.attachments.thumbnails(chatId: "1", entry: entry)
        _ = try? await store.attachments.thumbnails(chatId: "1", entry: entry)
        XCTAssertEqual(count("POST", ChatPaths.downloadPath), 1, "받았다는데 여전히 없으면 자동으로 다시 받지 않는다")
    }

    func testAutoPhotoSkipsFailedDownloads() async throws {
        let store = makeStore()
        let r = room()
        StubProtocol.handler = { req in
            req.url?.path == ChatPaths.downloadPath ? (500, Data(#"{"error":"가"}"#.utf8)) : (200, Self.photoPage)
        }
        store.user = admin
        await store.loadMessages(room: r)
        XCTAssertEqual(store.pendingRecentPhotos().map(\.id), ["m1"])
        _ = try? await store.attachments.download(chatId: r.id, messageId: "m1")
        XCTAssertTrue(store.pendingRecentPhotos().isEmpty, "썸네일·받기에서 실패한 사진은 방 열 때 자동 받기에서 건너뛴다")
    }

    func testLeavingRoomDuringDownloadIsNotRememberedAsFailed() async throws {
        let store = makeStore()
        let r = room()
        StubProtocol.handler = { req in
            if req.url?.path == ChatPaths.downloadPath {
                Thread.sleep(forTimeInterval: 0.3)
                return (200, Data(#"{"path":"/x/m1.jpg"}"#.utf8))
            }
            return (200, Self.photoPage)
        }
        store.user = admin
        await store.loadMessages(room: r)
        store.startAutoPhotoDownload(room: r)
        let task = try XCTUnwrap(store.autoPhotoTask)
        // 받기 요청이 실제로 나간 뒤 방을 떠난다
        for _ in 0..<100 where count("POST", ChatPaths.downloadPath) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(count("POST", ChatPaths.downloadPath), 1)
        store.leaveRoom(r.id)
        await task.value
        XCTAssertFalse(store.attachments.autoDownloadFailed(chatId: r.id, messageId: "m1"), "방을 떠나 끊긴 받기는 실패가 아니다")
        XCTAssertEqual(store.pendingRecentPhotos().map(\.id), ["m1"], "다시 들어오면 자동으로 받는다")
    }

    func testCancelledDownloadIsNotRememberedAsFailed() {
        XCTAssertTrue(AttachmentLoader.isCancellation(CancellationError()))
        XCTAssertTrue(AttachmentLoader.isCancellation(URLError(.cancelled)))
        XCTAssertFalse(AttachmentLoader.isCancellation(URLError(.timedOut)))
    }

    // MARK: 8. 방 목록 늦은 응답

    func testLoadRoomsIgnoredWithoutUser() async {
        StubProtocol.handler = { _ in (200, Data(#"[{"id":"1","display_name":"가","category":"client","member_count":2,"unread_count":0}]"#.utf8)) }
        let store = makeStore()
        let version = store.roomsVersion
        await store.loadRooms()
        XCTAssertTrue(store.rooms.isEmpty, "로그인 상태가 아니면 목록을 넣지 않는다")
        XCTAssertEqual(store.roomsVersion, version)
    }

    func testLoadRoomsDroppedWhenLoggedOutWhileLoading() async throws {
        StubProtocol.handler = { _ in
            Thread.sleep(forTimeInterval: 0.2)
            return (200, Data(#"[{"id":"1","display_name":"가","category":"client","member_count":2,"unread_count":0}]"#.utf8))
        }
        let store = makeStore()
        store.user = admin
        let loading = Task { await store.loadRooms() }
        for _ in 0..<100 where StubProtocol.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        // 응답을 기다리는 사이 로그아웃(세션 만료)됐다
        store.user = nil
        store.rooms = []
        await loading.value
        XCTAssertTrue(store.rooms.isEmpty, "늦게 온 목록으로 비운 목록을 되살리지 않는다")
    }

    func testLoadRoomsCancelledKeepsStateAndShowsNoIssue() async throws {
        StubProtocol.handler = { _ in
            Thread.sleep(forTimeInterval: 0.2)
            return (200, Data("[]".utf8))
        }
        let store = makeStore()
        store.user = admin
        store.rooms = [room("1")]
        let version = store.roomsVersion
        let loading = Task { await store.loadRooms() }
        for _ in 0..<100 where StubProtocol.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        loading.cancel()
        await loading.value
        XCTAssertEqual(store.rooms.map(\.id), ["1"])
        XCTAssertEqual(store.roomsVersion, version)
        XCTAssertEqual(store.issue, "")
        XCTAssertNotNil(store.user)
    }

    // MARK: 9. 방 목록 파생값 캐시

    func testRoomSummaryMatchesDirectComputation() {
        let rooms = [
            room("c1", unread: 2, stage: "progress", position: 2, last: "2026-12-13T09:00:00Z"),
            room("c2", unread: 1, stage: "progress", position: 1),
            room("c3", unread: 0),
            room("manual_sms_1", unread: 3),
            room("x1", category: "casual", unread: 4, stage: "progress"),
            room("x2", category: nil, unread: 5),
            room("c1", unread: 9),
        ]
        for admin in [true, false] {
            let summary = RoomSummary(rooms, admin: admin)
            XCTAssertEqual(summary.totalUnread, RoomFilterOptions.totalUnread(rooms, admin: admin))
            XCTAssertEqual(summary.boardRooms.map(\.id), BoardOrder.boardRooms(rooms, admin: admin).map(\.id))
            for stage in Stage.allCases {
                XCTAssertEqual(summary.column(stage).map(\.id), BoardOrder.column(rooms, stage: stage, admin: admin).map(\.id))
            }
            for category in RoomCategoryFilter.allCases {
                var options = RoomFilterOptions()
                options.category = category
                for channel in MessageChannel.allCases where channel != .external {
                    XCTAssertEqual(summary.unreadRooms(category: category, channel: channel),
                                   options.unreadRooms(rooms, channel: channel), "\(category) \(channel)")
                }
            }
        }
        let summary = RoomSummary(rooms, admin: true)
        XCTAssertEqual(summary.column(.progress).map(\.id), ["c2", "c1"], "보드 순서(position) 유지")
        XCTAssertEqual(summary.byID["c1"]?.unread_count, 2, "같은 id 는 앞의 것")
        XCTAssertNil(summary.byID["zz"])
    }

    func testStoreSummaryFollowsRoomsAndRole() async {
        let store = makeStore()
        store.rooms = [room("c1", unread: 2), room("x1", category: "casual", unread: 3)]
        XCTAssertEqual(store.roomSummary.totalUnread, 5, "로그인 전(관리자 아님)은 모든 방")
        store.user = admin
        XCTAssertEqual(store.roomSummary.totalUnread, 2, "관리자는 고객 방만")
        XCTAssertEqual(store.roomSummary.byID["x1"]?.name, "가")
        await store.logout()
        XCTAssertTrue(store.roomSummary.byID.isEmpty, "로그아웃하면 사전도 비운다")
        XCTAssertEqual(store.roomSummary.totalUnread, 0)
    }
}
