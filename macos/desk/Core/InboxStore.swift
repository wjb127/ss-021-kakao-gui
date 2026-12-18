import SwiftUI
import AppKit

enum ToastStyle: Equatable {
    case success, error, loading, info
}

enum CopyTrigger: Equatable {
    case all(UUID)
    case recent(UUID)
}

@MainActor
final class InboxStore: ObservableObject {
    @Published var logged = false
    @Published var currentUser: Identity.User?
    @Published var rooms: [Room] = []
    @Published var entries: [Entry] = [] {
        // 정렬·첨부 고르기는 메시지가 바뀔 때 한 번만 (대화창이 다시 그려질 때마다 2천여 개를 정렬하면 100~300ms 멈춘다)
        didSet { recomputeEntryViews() }
    }
    /// 시간순으로 정렬한 메시지 (entries 가 바뀔 때만 다시 계산)
    private(set) var sortedEntries: [Entry] = []
    /// 그중 사진·파일이 있는 메시지
    private(set) var mediaEntries: [Entry] = []

    /// 값이 바뀔 때만 넣는다. @Published 는 같은 값을 넣어도 화면 전체에 다시 그리라는 신호를 보내서,
    /// 15초마다 도는 자동 새로고침이 바뀐 게 없어도 창 전체를 여러 번 다시 그리게 했다
    private func assign<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<InboxStore, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
    /// 방 목록을 마지막으로 넣은 날 (날짜가 바뀌면 '어제' 표시가 달라지므로 내용이 같아도 한 번 다시 넣는다)
    private var roomsDay = Date.distantPast

    private func recomputeEntryViews() {
        sortedEntries = entries.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
        mediaEntries = sortedEntries.filter { $0.hasMedia }
    }
    @Published var selected: String?
    @Published var issue = ""
    @Published var loading = false
    @Published var messagesLoading = false
    @Published var syncPending = false
    @Published var hasMore = false
    @Published var totalMessages = 0
    @Published var admin = false

    // 외부 알림 묶음 (크몽·숨고, 관리자만)
    // ★ selected(카톡 방)와 selectedExternal 은 동시에 잡히지 않는다.
    //   외부 묶음을 고르면 selected 를 비워 가운데 영역에 카톡 작성창이 뜨지 않게 한다
    @Published var externalThreads: [ExternalThread] = []
    @Published var selectedExternal: Int?
    // 가운데 외부 화면용 상세 (selectedExternal 의 받은 메시지)
    @Published var externalDetail: ExternalThreadDetail?
    @Published var externalDetailLoading = false
    // 대화 목록이 '외부' 필터인지. 켜져 있으면 refresh() 가 카톡 방을 자동으로 고르지 않는다
    // (완료 처리로 외부 선택이 풀려도 작성창 있는 카톡 화면이 끼어들지 않게)
    @Published var externalFilterOn = false

    // Workspace coordination
    @Published var activeTab: WorkspaceTab = .inbox
    @Published var textMode = false
    @Published var inChatSearchOpen = false
    @Published var inChatSearchFocusNonce = 0
    @Published var globalSearchOpen = false
    @Published var inspectorVisible = true
    @Published var jumpTarget: (roomId: String, messageId: String, nonce: Int)?
    @Published var composerInsertText: String?
    @Published var toastMessage: String?
    /// 사진 크게 보기 (nil 이면 닫힘)
    @Published var photoViewer: PhotoViewerState?
    @Published var toastStyle: ToastStyle = .success
    // -deskOpenChat 실행 인자. 첫 방 선택에 한 번 쓰고 비운다
    private var launchChatPending: String? = UserDefaults.standard.string(forKey: "deskOpenChat")
    @Published var copyTrigger: CopyTrigger?

    private struct CachedRoomMessages {
        var entries: [Entry]
        var hasMore: Bool
        var total: Int
    }

    private var messageCache: [String: CachedRoomMessages] = [:]
    private var cacheOrder: [String] = []
    private let cacheLimit = 10
    private var loadedRoom: String?
    private var revision: Int?
    private var toastTask: Task<Void, Never>?

    private var session = URLSession(configuration: .ephemeral)
    private let baseURL = "http://localhost:3032"

    var cookies: [HTTPCookie] {
        session.configuration.httpCookieStorage?.cookies ?? []
    }

    private var savedCookie: HTTPCookie? {
        HTTPCookieStorage.shared.cookies(for: URL(string: "\(baseURL)/")!)?.first { $0.name == "kakao_team_session" }
    }

    func showToast(_ message: String, style: ToastStyle = .success) {
        toastTask?.cancel()
        toastStyle = style
        toastMessage = message
        // 진행 중 알림은 결과 알림이 덮을 때까지 남긴다 (최대 60초)
        let seconds: UInt64 = style == .loading ? 60 : (style == .error ? 3_500 : 2_200)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: style == .loading ? 60_000_000_000 : seconds * 1_000_000)
            if !Task.isCancelled {
                self?.toastMessage = nil
            }
        }
    }

    func restoreLogin() async {
        guard let cookie = savedCookie else { return }
        loading = true
        defer { loading = false }
        session.configuration.httpCookieStorage?.setCookie(cookie)
        do {
            let identity = try JSONDecoder().decode(Identity.self, from: await request("/api/auth/me"))
            currentUser = identity.user
            admin = identity.user.role == "admin"
            revision = identity.user.revision
            logged = true
            await refresh()
        } catch {
            if savedCookie != nil {
                issue = error.localizedDescription
            }
        }
    }

    func clear() {
        if let cookie = savedCookie { HTTPCookieStorage.shared.deleteCookie(cookie) }
        session.invalidateAndCancel()
        session = URLSession(configuration: .ephemeral)
        loadedRoom = nil
        messageCache.removeAll()
        cacheOrder.removeAll()
        hasMore = false
        totalMessages = 0
        admin = false
        currentUser = nil
        logged = false
        selected = nil
        rooms = []
        entries = []
        externalThreads = []
        selectedExternal = nil
        externalDetail = nil
        externalFilterOn = false
        issue = ""
        revision = nil
        updateDockBadge()
    }

    func request(
        _ path: String,
        body: [String: Any]? = nil,
        method: String = "POST",
        timeout: TimeInterval = 15
    ) async throws -> Data {
        let active = session
        guard let url = URL(string: baseURL + path) else {
            throw NSError(domain: "Inbox", code: 400, userInfo: [NSLocalizedDescriptionKey: "잘못된 요청 경로"])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let body {
            request.httpMethod = method
            request.setValue(baseURL, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await active.data(for: request)
        guard active === session else { throw CancellationError() }
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 401 { clear() }
        if status == 403 { entries = [] }
        guard status == 200 else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw NSError(domain: "Inbox", code: status ?? 0, userInfo: [NSLocalizedDescriptionKey: message ?? "연결을 확인해 주세요."])
        }
        return data
    }

    func login(_ name: String, _ password: String, remember: Bool) async {
        loading = true
        defer { loading = false }
        do {
            _ = try await request("/api/auth/login", body: ["username": name, "password": password, "rememberMe": remember])
            if let cookie = savedCookie { HTTPCookieStorage.shared.deleteCookie(cookie) }
            if remember, let cookie = cookies.first(where: { $0.name == "kakao_team_session" }) {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
            UserDefaults.standard.set(remember ? name : nil, forKey: "rememberedUsername")
            logged = true
            issue = ""
            await refresh()
        } catch {
            issue = error.localizedDescription
        }
    }

    func logout() async {
        _ = try? await request("/api/auth/logout", body: [:])
        clear()
    }

    func refresh() async {
        do {
            let identity = try JSONDecoder().decode(Identity.self, from: await request("/api/auth/me"))
            if revision != identity.user.revision {
                entries = []
                selected = nil
                rooms = []
                externalThreads = []
                selectedExternal = nil
                externalDetail = nil
                messageCache.removeAll()
                cacheOrder.removeAll()
            }
            assign(\.currentUser, identity.user)
            assign(\.admin, identity.user.role == "admin")
            revision = identity.user.revision

            let fresh = try JSONDecoder().decode([Room].self, from: await request("/api/chats"))
            let changed = fresh != rooms
            let today = Calendar.current.startOfDay(for: Date())
            DeskPerf.log("방 목록 새로고침 (\(fresh.count)개, 바뀜 \(changed))")
            if changed || today != roomsDay {
                rooms = fresh
                roomsDay = today
            }
            if !admin {
                assign(\.externalThreads, [])
                assign(\.selectedExternal, nil)
                if externalDetail != nil { externalDetail = nil }
            }
            // 외부 묶음을 보고 있거나 '외부' 필터면 카톡 방을 다시 고르지 않는다 (작성창이 되살아나지 않게)
            if selectedExternal == nil && !externalFilterOn && !fresh.contains(where: { $0.id == selected }) {
                // 실행 인자 -deskOpenChat <채팅ID> 로 처음 열 방을 고를 수 있다 (화면 점검용, 한 번만 적용)
                let launchChat = launchChatPending
                launchChatPending = nil
                selected = fresh.first(where: { $0.id == launchChat })?.id
                    ?? fresh.first(where: { $0.category == "client" })?.id ?? fresh.first?.id
                entries = []
            }
            updateDockBadge()
            assign(\.issue, "")
        } catch {
            if !Task.isCancelled {
                issue = error.localizedDescription
            }
        }
    }

    func updateDockBadge() {
        let unreadRooms = admin ? rooms.filter { $0.category == "client" } : rooms
        let total = unreadRooms.reduce(0) { $0 + max(0, $1.unread_count) }
        NSApp.dockTile.badgeLabel = total > 0 ? String(total) : nil
    }

    func selectRoom(_ id: String, jumpToMessageId: String? = nil) {
        DeskPerf.log("방 열기 (캐시 메시지 \(messageCache[id]?.entries.count ?? 0)개)")
        selectedExternal = nil
        if selected != id {
            selected = id
            if let cached = messageCache[id] {
                entries = cached.entries
                hasMore = cached.hasMore
                totalMessages = cached.total
                loadedRoom = id
            } else {
                entries = []
                hasMore = false
                totalMessages = 0
                loadedRoom = nil
            }
        }
        activeTab = .inbox
        if let msgId = jumpToMessageId {
            let nextNonce = (jumpTarget?.nonce ?? 0) + 1
            jumpTarget = (id, msgId, nextNonce)
        }
    }

    private func storeCache(roomId: String, entries: [Entry], hasMore: Bool, total: Int) {
        messageCache[roomId] = CachedRoomMessages(entries: entries, hasMore: hasMore, total: total)
        cacheOrder.removeAll { $0 == roomId }
        cacheOrder.append(roomId)
        while cacheOrder.count > cacheLimit {
            let oldest = cacheOrder.removeFirst()
            messageCache.removeValue(forKey: oldest)
        }
    }

    func read(_ id: String?, older: Bool = false, showSpinner: Bool = false, sync: Bool = true) async {
        DeskPerf.log("메시지 읽기 시작 (older \(older), sync \(sync))")
        defer { DeskPerf.log("메시지 읽기 끝 (메시지 \(entries.count)개)") }
        guard let id, let room = rooms.first(where: { $0.id == id }) else { return }
        if showSpinner && messageCache[id] == nil {
            messagesLoading = true
        }
        defer {
            if selected == id { assign(\.messagesLoading, false) }
        }
        do {
            var cursor = ""
            if older, let first = entries.first {
                var parts = URLComponents()
                parts.queryItems = [
                    URLQueryItem(name: "beforeTimestamp", value: first.timestamp),
                    URLQueryItem(name: "beforeId", value: first.id)
                ]
                cursor = "&" + (parts.percentEncodedQuery ?? "")
            }
            let encodedRoomId = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
            // 방을 열 때는 최근 100개만 (그리는 비용이 메시지 수에 비례). 위로 올려 더 불러올 때는 300개씩
            let limit = older ? 300 : 100
            let path = "/api/messages?paginated=1&limit=\(limit)&chatId=\(encodedRoomId)&memberCount=\(room.member_count)\(cursor)\(sync ? "" : "&sync=0")"
            let data = try await request(path)
            guard selected == id, !Task.isCancelled else { return }
            let page = try JSONDecoder().decode(MessagePage.self, from: data)
            let deletedIds = Set(page.deletedMessageIds ?? [])

            if older {
                let known = Set(entries.map(\.id))
                entries = page.messages.filter { !known.contains($0.id) } + entries
                hasMore = page.hasMore
            } else if loadedRoom == id, let boundary = page.messages.first?.timestamp, entries.first.map({ $0.timestamp < boundary }) == true {
                let olderKept = entries.filter { $0.timestamp < boundary }
                let pageIds = Set(page.messages.map(\.id))
                let merged = olderKept.filter { !pageIds.contains($0.id) && !deletedIds.contains($0.id) } + page.messages
                // 동기화 중 2초마다 다시 읽어도 내용이 같으면 대화창을 다시 배치하지 않는다
                if merged != entries { entries = merged }
            } else {
                if page.messages != entries { entries = page.messages }
                if hasMore != page.hasMore { hasMore = page.hasMore }
            }
            assign(\.totalMessages, page.total ?? entries.count)
            assign(\.syncPending, page.syncPending ?? false)
            loadedRoom = id
            if !older { scheduleSyncPoll(roomId: id) }
            storeCache(roomId: id, entries: entries, hasMore: hasMore, total: totalMessages)
            assign(\.issue, "")
        } catch {
            if selected == id && !Task.isCancelled {
                issue = error.localizedDescription
            }
        }
    }

    // 서버가 카카오 원본 동기화를 아직 하는 중이면(syncPending) 2초마다 다시 읽어
    // 끝난 결과를 받아 온다. 웹(app/page.tsx)과 같은 방식. 이게 없으면 "동기화 중…"이
    // 다음 수동 새로고침까지 남아 있었다. 최대 30회(약 1분)까지만 확인한다.
    private var syncPollTask: Task<Void, Never>?
    private var syncPollRoom: String?
    private var syncPollCount = 0

    private func scheduleSyncPoll(roomId: String) {
        guard syncPending else {
            syncPollTask?.cancel(); syncPollTask = nil; syncPollRoom = nil; syncPollCount = 0
            return
        }
        if syncPollRoom != roomId { syncPollRoom = roomId; syncPollCount = 0 }
        syncPollCount += 1
        guard syncPollCount <= 30 else { assign(\.syncPending, false); return }
        syncPollTask?.cancel()
        syncPollTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.selected == roomId else { return }
            await self.read(roomId, sync: false)
        }
    }

    func loadAround(roomId: String, messageId: String) async -> Bool {
        if entries.contains(where: { $0.id == messageId }) { return true }
        do {
            struct ContextResp: Decodable { let messages: [Entry] }
            let encodedRoom = roomId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? roomId
            let encodedMsg = messageId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? messageId
            let data = try await request("/api/messages?chatId=\(encodedRoom)&aroundMessageId=\(encodedMsg)&radius=60&sync=0")
            guard selected == roomId else { return false }
            let resp = try JSONDecoder().decode(ContextResp.self, from: data)
            var merged: [String: Entry] = [:]
            for e in entries { merged[e.id] = e }
            for e in resp.messages { merged[e.id] = e }
            entries = merged.values.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
            storeCache(roomId: roomId, entries: entries, hasMore: hasMore, total: max(totalMessages, entries.count))
            return entries.contains(where: { $0.id == messageId })
        } catch {
            showToast(error.localizedDescription, style: .error)
            return false
        }
    }

    func updateAttachmentPath(roomId: String, messageId: String, path: String) {
        if selected == roomId, let idx = entries.firstIndex(where: { $0.id == messageId }) {
            entries[idx].localFilePath = path
            storeCache(roomId: roomId, entries: entries, hasMore: hasMore, total: totalMessages)
        } else if var cached = messageCache[roomId], let idx = cached.entries.firstIndex(where: { $0.id == messageId }) {
            cached.entries[idx].localFilePath = path
            messageCache[roomId] = cached
        }
    }

    func move(_ room: Room, to stage: Stage, before target: Room? = nil) async {
        do {
            var body: [String: Any] = [
                "chatId": room.id,
                "stage": stage.rawValue,
                "revision": room.board?.revision ?? 0
            ]
            if let target {
                var order = rooms
                    .filter { $0.id != room.id && ($0.board?.stage ?? "new") == stage.rawValue }
                    .sorted { ($0.board?.position ?? 0) < ($1.board?.position ?? 0) }
                if let index = order.firstIndex(where: { $0.id == target.id }) {
                    order.insert(room, at: index)
                    body["order"] = order.map { ["id": $0.id, "revision": $0.board?.revision ?? 0] as [String: Any] }
                }
            }
            _ = try await request("/api/board", body: body)
            await refresh()
        } catch {
            let message = error.localizedDescription
            await refresh()
            issue = message
        }
    }

    func setCategory(_ roomId: String, category: String?) async {
        do {
            let body: [String: Any] = ["chatId": roomId, "category": category as Any]
            _ = try await request("/api/categorize", body: body)
            await refresh()
            showToast(category == nil ? "분류 해제됨" : "분류 변경됨")
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func createManualChat(_ displayName: String) async {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let data = try await request("/api/manual-chat", body: ["displayName": trimmed])
            let result = try JSONDecoder().decode([String: String].self, from: data)
            await refresh()
            if let id = result["id"] {
                selectRoom(id)
            }
            showToast("새 대화를 만들었습니다")
        } catch {
            issue = error.localizedDescription
        }
    }

    func deleteManualChat(_ roomId: String) async {
        guard roomId.hasPrefix("manual_") else { return }
        do {
            _ = try await request("/api/manual-chat", body: ["chatId": roomId], method: "DELETE")
            messageCache.removeValue(forKey: roomId)
            await refresh()
            showToast("수동 대화를 삭제했습니다")
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    // MARK: - 외부 알림 묶음 (관리자 전용 /api/external)

    // 크몽·숨고 열린 묶음 목록. request() 는 403 이면 entries 를 비우므로 관리자일 때만 부른다.
    // 실패해도 카톡 목록·issue 는 건드리지 않고 토스트만 띄운다
    func loadExternal() async {
        guard admin else {
            externalThreads = []
            return
        }
        do {
            let list = try JSONDecoder().decode(ExternalThreadList.self, from: await request("/api/external"))
            assign(\.externalThreads, list.threads)
        } catch {
            if !Task.isCancelled {
                showToast("외부 알림을 불러오지 못했습니다: \(error.localizedDescription)", style: .error)
            }
        }
    }

    // 대화 목록 '외부' 필터 켜고 끄기 (RoomListView 가 부른다).
    // 켤 때: 보고 있던 카톡 방 선택을 비워 외부 목록 옆에 카톡 작성창이 남지 않게 한다.
    // 끌 때: 남아 있는 외부 선택을 푼다 (탭을 오가며 목록이 '고객' 으로 돌아온 경우 등). 카톡 방 재선택은 RoomListView 가 한다
    func setExternalFilter(_ on: Bool) {
        assign(\.externalFilterOn, on)
        if on {
            if selectedExternal == nil && selected != nil {
                selected = nil
                entries = []
                hasMore = false
                totalMessages = 0
                loadedRoom = nil
            }
        } else if selectedExternal != nil {
            selectedExternal = nil
            externalDetail = nil
        }
    }

    // 외부 묶음 선택. 카톡 방 선택(selected)과 메시지를 비워 가운데 영역에 작성창이 뜨지 않게 한다
    func selectExternal(_ id: Int) {
        if selectedExternal != id { externalDetail = nil }
        selectedExternal = id
        selected = nil
        entries = []
        hasMore = false
        totalMessages = 0
        loadedRoom = nil
        activeTab = .inbox
    }

    // 외부 묶음 상세 (GET /api/external?id=). 응답이 오는 사이 다른 묶음을 고르면 결과를 버린다.
    // 묶음이 사라졌으면(404: 30일 정리 등) 선택을 풀고 목록을 다시 읽는다
    func loadExternalDetail(_ id: Int, showSpinner: Bool = false) async {
        guard admin else { return }
        if showSpinner { externalDetailLoading = true }
        defer { if selectedExternal == id { externalDetailLoading = false } }
        do {
            let data = try await request("/api/external?id=\(id)")
            guard selectedExternal == id, !Task.isCancelled else { return }
            externalDetail = try JSONDecoder().decode(ExternalThreadDetail.self, from: data)
        } catch {
            guard selectedExternal == id, !Task.isCancelled else { return }
            if (error as NSError).code == 404 {
                selectedExternal = nil
                externalDetail = nil
                await loadExternal()
            } else {
                showToast("외부 알림을 불러오지 못했습니다: \(error.localizedDescription)", style: .error)
            }
        }
    }

    // 사이트 메시지함 열기. 답장은 사람이 사이트에서 직접 한다 (이 앱에서 보내지 않음).
    // 레이더와 같이 로그인 세션이 있는 ego lite 를 먼저 쓰고, 없으면 기본 브라우저
    func openExternalSite(_ channel: String) {
        let address: String
        switch channel {
        case "kmong": address = "https://kmong.com/inboxes"
        case "soomgo": address = "https://soomgo.com/pro/chats"
        default: return
        }
        guard let url = URL(string: address) else { return }
        if let ego = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.citrolabs.ego.lite") {
            NSWorkspace.shared.open([url], withApplicationAt: ego, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // 외부 묶음 완료 처리 (POST /api/external).
    // 완료한 묶음이 선택돼 있었으면 목록의 다음 묶음을 고른다 (없으면 선택 없음 — 카톡 방으로 넘어가지 않음)
    func completeExternal(_ id: Int) async {
        do {
            _ = try await request("/api/external", body: ["id": id, "status": "done"])
            let wasSelected = selectedExternal == id
            let oldIndex = externalThreads.firstIndex(where: { $0.id == id })
            await loadExternal()
            if wasSelected && selectedExternal == id {
                let remaining = externalThreads.filter { $0.id != id }
                if remaining.isEmpty {
                    selectedExternal = nil
                    externalDetail = nil
                } else {
                    let next = remaining[min(oldIndex ?? 0, remaining.count - 1)]
                    selectExternal(next.id)
                }
            }
            showToast("완료 처리했습니다")
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    // 외부 묶음 합치기 (POST /api/external action=merge).
    // 크몽 알림엔 보낸 사람 정보가 없어 한 대화가 여러 묶음으로 쪼개진다 → 사람이 골라 합친다.
    // source 묶음의 메시지가 target 으로 옮겨지고 source 는 목록에서 사라진다. 합친 뒤 target 을 연다
    func mergeExternal(into targetId: Int, from sourceId: Int) async {
        do {
            _ = try await request("/api/external", body: ["action": "merge", "targetId": targetId, "sourceIds": [sourceId]])
            await loadExternal()
            selectExternal(targetId)
            await loadExternalDetail(targetId)
            showToast("묶음을 합쳤습니다")
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    // 외부 묶음 제목 바꾸기 (POST /api/external action=rename). 고객 이름을 달아 구분하는 용도
    func renameExternal(_ id: Int, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try await request("/api/external", body: ["action": "rename", "id": id, "title": trimmed])
            await loadExternal()
            if selectedExternal == id { await loadExternalDetail(id) }
            showToast("제목을 바꿨습니다")
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func sendMessage(roomId: String, text: String) async throws {
        struct SendResp: Decodable { let message: Entry? }
        let data = try await request("/api/send-message", body: ["chatId": roomId, "text": text, "confirmed": true], timeout: 75)
        if let resp = try? JSONDecoder().decode(SendResp.self, from: data), let msg = resp.message, selected == roomId {
            if !entries.contains(where: { $0.id == msg.id }) {
                entries.append(msg)
            }
        }
        await read(roomId)
        showToast("메시지를 보냈습니다")
    }
}
