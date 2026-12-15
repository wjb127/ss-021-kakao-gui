import XCTest
@testable import InboxMobile

/// 2번 묶음: 첨부 받기·캐시, 복사, 검색, 메시지 이동, 동기화 대기, 메일 요청 (전부 가짜 서버 StubProtocol)
@MainActor
final class ChatToolsTests: XCTestCase {
    private var cacheDir: URL!

    override func setUp() {
        StubProtocol.reset()
        cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("ChatToolsTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        StubProtocol.reset()
        try? FileManager.default.removeItem(at: cacheDir)
    }

    private func makeStore() -> MobileStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "ChatToolsTests")!
        defaults.removePersistentDomain(forName: "ChatToolsTests")
        let api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
        return MobileStore(api: api, attachments: AttachmentLoader(api: api, directory: cacheDir))
    }

    private func room(_ id: String = "1") -> Room {
        Room(id: id, display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
    }

    private func photo(_ id: String, urls: Int = 1, downloaded: String? = nil, minute: Int = 1) -> Entry {
        var e = Entry(id: id, sender_id: nil, sender_name: "가", text: "사진", is_from_me: false,
                      timestamp: String(format: "2026-12-13T09:%02d:00+09:00", minute), type: urls > 1 ? "multi_photo" : "photo")
        e.attachment = Entry.Attachment(name: nil, url: urls == 1 ? "https://cdn.test/a.jpg" : nil,
                                        imageUrls: urls > 1 ? (0..<urls).map { "https://cdn.test/\($0).jpg" } : nil,
                                        thumbnailUrl: nil, thumbnailUrls: nil, mt: "image/jpeg")
        e.localFilePath = downloaded
        return e
    }

    private func query(_ req: URLRequest?) -> [String: String] {
        let items = URLComponents(url: req!.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

    // MARK: 첨부 경로

    func testAttachmentPathEncodesPlusAndSpace() {
        XCTAssertEqual(
            ChatPaths.attachment(chatId: "a+b c", messageId: "m1", index: 2),
            "/api/attachments?chatId=a%2Bb%20c&messageId=m1&index=2"
        )
    }

    func testDownloadBodyAddsForceOnlyWhenAsked() {
        let plain = ChatPaths.downloadBody(chatId: "1", messageId: "m1")
        XCTAssertEqual(plain["chatId"] as? String, "1")
        XCTAssertEqual(plain["messageId"] as? String, "m1")
        XCTAssertNil(plain["force"])
        XCTAssertEqual(ChatPaths.downloadBody(chatId: "1", messageId: "m1", force: true)["force"] as? Bool, true)
    }

    // MARK: 404 → 받기 → 다시 받기

    func test404DownloadsOnceThenRetriesAndCaches() async throws {
        let store = makeStore()
        var gets = 0
        StubProtocol.handler = { req in
            if req.url?.path == "/api/download-attachment" {
                return (200, Data(#"{"path":"/x/m1_가.jpg","paths":["/x/m1_가.jpg"],"count":1,"partial":false}"#.utf8))
            }
            gets += 1
            return gets == 1 ? (404, Data(#"{"error":"먼저 첨부파일을 다운로드해 주세요."}"#.utf8)) : (200, Self.jpeg)
        }
        StubProtocol.headers = { req in
            req.url?.path == "/api/attachments" ? ["Content-Disposition": "attachment; filename*=UTF-8''m1_%EA%B0%80.jpg"] : nil
        }
        let entry = photo("m1")
        let url = try await store.attachments.file(chatId: "1", entry: entry, index: 0)
        XCTAssertEqual(url?.lastPathComponent, "m1_가.jpg")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(url)), Self.jpeg)

        let paths = StubProtocol.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
        XCTAssertEqual(paths, ["GET /api/attachments", "POST /api/download-attachment", "GET /api/attachments"])
        let post = StubProtocol.requests[1]
        XCTAssertEqual(StubProtocol.bodyJSON(post)?["chatId"] as? String, "1")
        XCTAssertEqual(StubProtocol.bodyJSON(post)?["messageId"] as? String, "m1")
        XCTAssertNil(StubProtocol.bodyJSON(post)?["force"])
        XCTAssertEqual(post.value(forHTTPHeaderField: "Origin"), "https://example.test")
        XCTAssertEqual(query(StubProtocol.requests[0])["index"], "0")

        // 두 번째는 앱 캐시에서 (요청 없음)
        StubProtocol.requests.removeAll()
        let again = try await store.attachments.file(chatId: "1", entry: entry, index: 0)
        XCTAssertEqual(again, url)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testSecondIndex404IsEndWithoutDownload() async throws {
        let store = makeStore()
        StubProtocol.handler = { _ in (404, Data(#"{"error":"첨부파일을 찾을 수 없어요."}"#.utf8)) }
        let url = try await store.attachments.file(chatId: "1", entry: photo("m1", urls: 3), index: 1)
        XCTAssertNil(url)
        XCTAssertEqual(StubProtocol.requests.map(\.httpMethod), ["GET"], "index 1 이상의 404 는 받기를 다시 시키지 않는다")
    }

    func testStill404AfterDownloadReturnsNilOnce() async throws {
        let store = makeStore()
        StubProtocol.handler = { req in
            req.url?.path == "/api/download-attachment" ? (200, Data(#"{"path":"/x/a.jpg"}"#.utf8)) : (404, Data("{}".utf8))
        }
        let url = try await store.attachments.file(chatId: "1", entry: photo("m1"), index: 0)
        XCTAssertNil(url)
        XCTAssertEqual(StubProtocol.requests.count, 3, "받기는 한 번만, 무한 반복하지 않는다")
    }

    func testMultiPhotoFetchesEveryIndexWithFallbackNames() async throws {
        let store = makeStore()
        StubProtocol.handler = { _ in (200, Self.jpeg) }
        let urls = try await store.attachments.files(chatId: "1", entry: photo("m2", urls: 3, downloaded: "/x/kakao_m2"))
        XCTAssertEqual(urls.count, 3)
        XCTAssertEqual(StubProtocol.requests.compactMap { self.query($0)["index"] }, ["0", "1", "2"])
        // 헤더가 없으면 메시지 id + 장 번호, 확장자는 바이트로 추정
        XCTAssertEqual(urls.map(\.lastPathComponent), ["m2_1.jpg", "m2_2.jpg", "m2_3.jpg"])
    }

    func testDownloadResponseCountIsUsedWhenNoImageUrls() async throws {
        let store = makeStore()
        StubProtocol.handler = { _ in (200, Data(#"{"path":"/x/kakao_m3","paths":["/x/1.jpg","/x/2.jpg"],"count":2}"#.utf8)) }
        var entry = Entry(id: "m3", sender_id: nil, sender_name: nil, text: "", is_from_me: false,
                          timestamp: "2026-12-13T09:00:00+09:00", type: "multi_photo")
        entry.chat_id = "1"
        XCTAssertEqual(store.attachments.expectedCount(entry), 1)
        _ = try await store.attachments.download(chatId: "1", messageId: "m3")
        XCTAssertEqual(store.attachments.expectedCount(entry), 2)
    }

    func testForceDownloadSendsForceAndClearsAppCache() async throws {
        let store = makeStore()
        StubProtocol.handler = { req in
            req.url?.path == "/api/download-attachment" ? (200, Data(#"{"path":"/x/a.jpg"}"#.utf8)) : (200, Self.jpeg)
        }
        let entry = photo("m1", downloaded: "/x/a.jpg")
        _ = try await store.attachments.file(chatId: "1", entry: entry, index: 0)
        XCTAssertNotNil(store.attachments.cachedFile(chatId: "1", messageId: "m1", index: 0))
        _ = try await store.attachments.download(chatId: "1", messageId: "m1", force: true)
        XCTAssertEqual(StubProtocol.bodyJSON(StubProtocol.lastRequest!)?["force"] as? Bool, true)
        XCTAssertNil(store.attachments.cachedFile(chatId: "1", messageId: "m1", index: 0))
    }

    func testFileNameFromDispositionAndSniff() {
        XCTAssertEqual(AttachmentLoader.fileName(disposition: "attachment; filename*=UTF-8''%EA%B0%80.pdf", fallback: "x", data: Data()), "가.pdf")
        XCTAssertEqual(AttachmentLoader.fileName(disposition: nil, fallback: "가", data: Data([0x25, 0x50, 0x44, 0x46])), "가.pdf")
        XCTAssertEqual(AttachmentLoader.fileName(disposition: nil, fallback: "a/b", data: Data([0x89, 0x50, 0x4E, 0x47])), "a_b.png")
        XCTAssertEqual(AttachmentLoader.sniffExtension(Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])), "mp4")
    }

    func testDiskTrimRemovesOldestOverLimit() throws {
        let fm = FileManager.default
        for (i, name) in ["old", "new"].enumerated() {
            let folder = cacheDir.appendingPathComponent(name).appendingPathComponent("0")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("a.bin")
            try Data(count: 1000).write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(1000 + i))], ofItemAtPath: file.path)
        }
        AttachmentLoader.trim(root: cacheDir, limit: 1500)
        XCTAssertFalse(fm.fileExists(atPath: cacheDir.appendingPathComponent("old").path))
        XCTAssertTrue(fm.fileExists(atPath: cacheDir.appendingPathComponent("new").path))
    }

    func testImageLRUDropsLeastRecentlyUsed() {
        var lru = ImageLRU(limit: 2)
        let image = UIImage()
        lru.set("a", image)
        lru.set("b", image)
        _ = lru.get("a")
        lru.set("c", image)
        XCTAssertNil(lru.get("b"))
        XCTAssertNotNil(lru.get("a"))
        XCTAssertEqual(lru.count, 2)
    }

    func testLogoutClearsAttachmentCache() async throws {
        let store = makeStore()
        StubProtocol.handler = { _ in (200, Self.jpeg) }
        _ = try await store.attachments.file(chatId: "1", entry: photo("m1", downloaded: "/x/a.jpg"), index: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheDir.path))
        await store.logout()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDir.path), "로그아웃하면 고객 사진 캐시를 지운다")
    }

    // MARK: 전체다운로드 대상 (최신부터 최대 20개)

    func testBulkDownloadTargets() {
        var entries = (0..<25).map { photo("p\($0)", minute: $0) }
        entries.append(photo("done", downloaded: "/x/done.jpg", minute: 30))
        var sms = Entry(id: "s1", sender_id: nil, sender_name: nil, text: "", is_from_me: false,
                        timestamp: "2026-12-13T09:59:00+09:00", type: "photo")
        sms.chat_id = "manual_sms_1"
        sms.localFilePath = "/Users/가/.kakaocli/sms-attachments/a.jpg"
        entries.append(sms)
        let targets = MobileStore.bulkDownloadTargets(entries)
        XCTAssertEqual(targets.count, 20)
        XCTAssertEqual(targets.first?.id, "s1", "문자 첨부는 다운로드 폴더로 아직 안 옮겼으면 대상")
        XCTAssertFalse(targets.contains { $0.id == "done" })
        XCTAssertEqual(targets[1].id, "p24", "최신부터")
    }

    func testAutoPhotoDownloadMarksDownloaded() async throws {
        let store = makeStore()
        let r = room()
        StubProtocol.handler = { req in
            if req.url?.path == "/api/download-attachment" { return (200, Data(#"{"path":"/x/m1.jpg","paths":["/x/m1.jpg"]}"#.utf8)) }
            return (200, Data(#"{"messages":[{"id":"m1","sender_id":null,"sender_name":"가","text":"사진","is_from_me":false,"timestamp":"2026-12-13T09:00:00+09:00","type":"photo","attachment":{"url":"https://cdn.test/a.jpg"}}],"hasMore":false}"#.utf8))
        }
        store.user = Identity.User(id: "u", username: nil, displayName: nil, role: "admin")
        await store.loadMessages(room: r)
        XCTAssertEqual(store.pendingRecentPhotos().map(\.id), ["m1"])
        store.startAutoPhotoDownload(room: r)
        for _ in 0..<200 where !(store.entries.first?.isDownloaded ?? false) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.entries.first?.localFilePath, "/x/m1.jpg")
        XCTAssertTrue(store.pendingRecentPhotos().isEmpty, "한 번 시도한 사진은 다시 고르지 않는다")
    }

    // MARK: 복사 (export)

    func testExportPathAndText() async throws {
        let store = makeStore()
        let r = room("a+b")
        StubProtocol.handler = { req in
            if req.url?.path == "/api/messages/export" {
                return (200, Data(#"{"messages":[{"id":"e1","sender_id":null,"sender_name":"가","text":"나","is_from_me":false,"timestamp":"2026-12-13T09:01:00+09:00","type":"text"},{"id":"e0","sender_id":null,"sender_name":"가","text":"옛","is_from_me":false,"timestamp":"2026-12-01T09:00:00+09:00","type":"text"}],"since":"2026-12-10T00:00:00.000Z","sourceLine":"chat_id: a+b"}"#.utf8))
            }
            return (200, Data(#"{"messages":[{"id":"e2","sender_id":null,"sender_name":null,"text":"","is_from_me":true,"timestamp":"2026-12-13T09:02:00+09:00","type":"photo","localFilePath":"/x/p.jpg"}],"hasMore":false}"#.utf8))
        }
        await store.loadMessages(room: r)
        let out = try await store.exportText(room: r, all: false, days: 3)
        let q = query(StubProtocol.lastRequest)
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/messages/export")
        XCTAssertEqual(q["chatId"], "a+b")
        XCTAssertEqual(q["scope"], "recent")
        XCTAssertEqual(q["days"], "3")
        XCTAssertTrue(StubProtocol.lastRequest?.url?.absoluteString.contains("chatId=a%2Bb") == true)
        XCTAssertEqual(out?.count, 2, "since 이전(e0)은 빼고 화면 메시지(e2)는 합친다")
        XCTAssertEqual(out?.text, """
        [2026-12-13T09:01:00+09:00] 가: 나
        [2026-12-13T09:02:00+09:00] 나: [photo] [다운로드됨: /x/p.jpg]

        chat_id: a+b
        """)
        XCTAssertEqual(ChatPaths.export(chatId: "1", all: true, days: 2), "/api/messages/export?chatId=1&scope=all&days=2")
    }

    func testPlainTextMatchesDeskFormat() {
        var deleted = Entry(id: "1", sender_id: nil, sender_name: "가", text: "나", is_from_me: false,
                            timestamp: "2026-12-13T09:01:00+09:00", type: "text")
        deleted.is_deleted = true
        let pic = photo("2", minute: 2)
        let text = ChatText.plain(chatId: "c1", entries: [deleted, pic])
        XCTAssertEqual(text, """
        [2026-12-13 09:01] 가 (삭제됨, 원문 보존): 나

        [2026-12-13 09:02] 가: 사진 [미다운로드: 사진]

        # chat_id: c1 · 2건
        """)
        XCTAssertEqual(ChatText.plain(chatId: "c1", entries: []), "표시할 메시지가 없습니다.")
    }

    // MARK: 대화 내 검색 · 메시지로 이동

    func testSearchPathAndSortedHits() async throws {
        let store = makeStore()
        StubProtocol.handler = { _ in
            (200, Data(#"{"query":"가","messages":[{"id":"b","chatId":"1","text":"가","snippet":"가","isFromMe":false,"senderName":null,"timestamp":"2026-12-13T09:05:00+09:00","type":"text"},{"id":"a","chatId":"1","text":"가","snippet":"가","isFromMe":true,"senderName":null,"timestamp":"2026-12-13T09:01:00+09:00","type":"text"}],"memos":[],"requests":[]}"#.utf8))
        }
        let result = try await store.searchInChat(room: room("x y"), query: "가+나")
        XCTAssertEqual(result.hits.map(\.id), ["a", "b"])
        let url = StubProtocol.lastRequest?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("/api/search?q=%EA%B0%80%2B%EB%82%98&chatId=x%20y"), url)
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "GET")
    }

    func testLoadAroundMergesAndSorts() async {
        let store = makeStore()
        let r = room()
        StubProtocol.handler = { req in
            if req.url?.query?.contains("aroundMessageId") == true {
                return (200, Data(#"{"messages":[{"id":"o1","sender_id":null,"sender_name":null,"text":"가","is_from_me":false,"timestamp":"2026-12-01T09:00:00+09:00","type":"text"},{"id":"o2","sender_id":null,"sender_name":null,"text":"가","is_from_me":false,"timestamp":"2026-12-01T09:01:00+09:00","type":"text"}],"targetId":"o2"}"#.utf8))
            }
            return (200, Data(#"{"messages":[{"id":"n1","sender_id":null,"sender_name":null,"text":"가","is_from_me":false,"timestamp":"2026-12-13T09:00:00+09:00","type":"text"}],"hasMore":true}"#.utf8))
        }
        await store.loadMessages(room: r)
        StubProtocol.requests.removeAll()
        let ok = await store.loadAround(room: r, messageId: "o2")
        XCTAssertTrue(ok)
        XCTAssertEqual(store.entries.map(\.id), ["o1", "o2", "n1"])
        let q = query(StubProtocol.lastRequest)
        XCTAssertEqual(q["chatId"], "1")
        XCTAssertEqual(q["aroundMessageId"], "o2")
        XCTAssertEqual(q["radius"], "60")
        XCTAssertEqual(q["sync"], "0")

        // 이미 화면에 있으면 요청하지 않는다
        StubProtocol.requests.removeAll()
        let again = await store.loadAround(room: r, messageId: "n1")
        XCTAssertTrue(again)
        XCTAssertTrue(StubProtocol.requests.isEmpty)

        // 못 찾으면 false + 토스트
        StubProtocol.handler = { _ in (200, Data(#"{"messages":[]}"#.utf8)) }
        let missing = await store.loadAround(room: r, messageId: "zz")
        XCTAssertFalse(missing)
    }

    // MARK: 동기화 대기 (2초마다 sync=0, 최대 30회)

    func testSyncPendingPollsWithSync0UntilDone() async throws {
        let store = makeStore()
        store.syncPollInterval = .milliseconds(10)
        var calls = 0
        StubProtocol.handler = { _ in
            calls += 1
            let pending = calls < 3
            return (200, Data(#"{"messages":[],"hasMore":false,"syncPending":\#(pending)}"#.utf8))
        }
        await store.loadMessages(room: room())
        XCTAssertTrue(store.syncPending)
        for _ in 0..<200 where store.syncPending { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.syncPending)
        XCTAssertEqual(StubProtocol.requests.count, 3)
        XCTAssertNil(query(StubProtocol.requests[0])["sync"], "처음 읽기는 동기화를 시킨다")
        XCTAssertEqual(query(StubProtocol.requests[1])["sync"], "0")
        XCTAssertEqual(query(StubProtocol.requests[2])["sync"], "0")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(StubProtocol.requests.count, 3, "끝나면 더 읽지 않는다")
    }

    func testMessagesPathSyncZeroIsLast() {
        let path = MobileStore.messagesPath(room: room(), before: nil, limit: 100, sync: false)
        XCTAssertTrue(path.hasPrefix("/api/messages?paginated=1&limit=100&chatId=1&memberCount=2"))
        XCTAssertTrue(path.hasSuffix("&sync=0"))
        XCTAssertFalse(MobileStore.messagesPath(room: room(), before: nil, limit: 100).contains("sync"))
    }

    // MARK: 메일 방

    func testMailPaths() {
        XCTAssertEqual(ChatPaths.mailList(chatId: "manual_mail_1"), "/api/mail?chatId=manual_mail_1")
        XCTAssertEqual(ChatPaths.mailHTML(chatId: "manual_mail_1", messageId: "m+1", images: false), "/api/mail?chatId=manual_mail_1&id=m%2B1")
        XCTAssertEqual(ChatPaths.mailHTML(chatId: "manual_mail_1", messageId: "m1", images: true), "/api/mail?chatId=manual_mail_1&id=m1&images=1")
        XCTAssertEqual(ChatPaths.mailPreview(chatId: "manual_mail_1", replyTo: nil), "/api/mail?chatId=manual_mail_1&preview=1")
        XCTAssertEqual(ChatPaths.mailPreview(chatId: "manual_mail_1", replyTo: "m1"), "/api/mail?chatId=manual_mail_1&preview=1&replyTo=m1")
    }

    func testMailReplyPostsConfirmedTrue() async {
        let store = makeStore()
        let r = Room(id: "manual_mail_1", display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        StubProtocol.handler = { req in
            req.url?.path == "/api/mail" ? (200, Data(#"{"ok":true,"message":"가"}"#.utf8)) : (200, Data(#"{"messages":[],"hasMore":false}"#.utf8))
        }
        await store.loadMessages(room: r)
        StubProtocol.requests.removeAll()
        let outcome = await store.sendMail(room: r, text: "나", replyToMessageId: "m1")
        XCTAssertEqual(outcome, .sent)
        let post = StubProtocol.requests[0]
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.url?.path, "/api/mail")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Origin"), "https://example.test")
        let body = StubProtocol.bodyJSON(post)
        XCTAssertEqual(body?["chatId"] as? String, "manual_mail_1")
        XCTAssertEqual(body?["action"] as? String, "reply")
        XCTAssertEqual(body?["text"] as? String, "나")
        XCTAssertEqual(body?["replyToMessageId"] as? String, "m1")
        XCTAssertEqual(body?["confirmed"] as? Bool, true)
        XCTAssertEqual(StubProtocol.requests.last?.url?.path, "/api/messages", "보낸 뒤 대화를 다시 읽는다")
    }

    func testMailReplyServerErrorIsUnknownNoRetry() async {
        let store = makeStore()
        let r = Room(id: "manual_mail_1", display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        StubProtocol.handler = { req in
            req.url?.path == "/api/mail" ? (502, Data(#"{"error":"가"}"#.utf8)) : (200, Data(#"{"messages":[],"hasMore":false}"#.utf8))
        }
        let outcome = await store.sendMail(room: r, text: "나", replyToMessageId: "m1")
        XCTAssertEqual(outcome, .unknown)
        XCTAssertEqual(StubProtocol.requests.filter { $0.url?.path == "/api/mail" }.count, 1, "자동 재시도 없음")
    }

    func testMailForbiddenIsFailed() async {
        let store = makeStore()
        let r = Room(id: "manual_mail_1", display_name: "가", category: nil, member_count: 2, unread_count: 0, last_message_at: nil, last_message_preview: nil)
        StubProtocol.handler = { _ in (403, Data(#"{"error":"발송이 꺼져 있어요"}"#.utf8)) }
        let outcome = await store.sendMail(room: r, text: "나", replyToMessageId: "m1")
        XCTAssertEqual(outcome, .failed("발송이 꺼져 있어요"))
    }

    func testMailTextSplitAndQuote() {
        let parts = MailText.split("[가]\n\n나\n> 다")
        XCTAssertEqual(parts.subject, "가")
        XCTAssertEqual(parts.body, "나\n> 다")
        XCTAssertEqual(MailText.quoteStart(["나", "> 다"]), 1)
        XCTAssertEqual(MailText.split("본문").subject, "")
    }

    func testMailModelsDecode() throws {
        let list = try JSONDecoder().decode(MailListResponse.self, from: Data(#"{"items":[{"messageId":"m1","account":"gmail","subject":"가","fromAddr":"a@test","fromName":"나","replyTo":"a@test","hasHtml":true,"htmlTruncated":false}]}"#.utf8))
        XCTAssertEqual(list.items.first?.subject, "가")
        let preview = try JSONDecoder().decode(MailPreview.self, from: Data(#"{"messageId":"m1","accountLabel":"지메일","from":"a@test","to":"b@test","subject":"Re: 가"}"#.utf8))
        XCTAssertEqual(preview.messageId, "m1")
    }

    // MARK: 토스트

    func testToastShowAndHide() {
        let store = makeStore()
        store.showToast("가", style: .loading)
        XCTAssertEqual(store.toast, ToastState(message: "가", style: .loading))
        store.showToast("나")
        XCTAssertEqual(store.toast?.style, .success)
        store.hideToast()
        XCTAssertNil(store.toast)
    }
}
