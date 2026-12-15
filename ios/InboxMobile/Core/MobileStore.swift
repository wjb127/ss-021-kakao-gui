import Foundation

/// 발송 결과. unknown 은 서버가 보냈는지 알 수 없는 경우라 화면에서 재시도 대신 대화를 확인하게 한다
enum SendOutcome: Equatable { case sent, failed(String), unknown }

/// 하단 토스트 종류 (데스크 ToastStyle)
enum ToastStyle: Equatable { case success, error, loading, info }

struct ToastState: Equatable {
    let message: String
    let style: ToastStyle
}

@MainActor
final class MobileStore: ObservableObject {
    static let sendPath = "/api/send-message"

    let api: APIClient
    @Published var user: Identity.User? {
        didSet { if oldValue?.role != user?.role { roomSummary = RoomSummary(rooms, admin: isAdmin) } }
    }
    @Published var restoring = true
    /// 바뀔 때마다 파생값(안 읽음 합계·보드 칸·id 사전)을 한 번만 다시 계산한다
    @Published var rooms: [Room] = [] {
        didSet { roomSummary = RoomSummary(rooms, admin: isAdmin) }
    }
    /// rooms 에서 한 번 계산해 둔 값. 화면은 body 마다 거르고 정렬하지 않고 이것을 쓴다.
    /// rooms 발행으로 이미 다시 그려지므로 따로 발행하지 않는다
    private(set) var roomSummary = RoomSummary([], admin: false)
    @Published var entries: [Entry] = []
    @Published var hasMore = false
    /// 대화창 머리의 "메시지 N개" (서버 total, 없으면 불러온 수)
    @Published private(set) var totalMessages = 0
    /// 서버가 카카오 원본 동기화를 아직 하는 중 (머리에 "동기화 중…")
    @Published private(set) var syncPending = false
    /// 방 목록을 받을 때마다 1 올린다. Room == 가 id 만 비교해 rooms 의 onChange 로는 안읽음·시간 변화를 못 잡는다
    @Published private(set) var roomsVersion = 0
    @Published private(set) var currentRoomID: String?
    @Published private(set) var loadingOlder = false
    @Published private(set) var sending = false
    @Published var issue = ""
    /// 하단 토스트 (복사·다운로드 진행/완료/실패)
    @Published private(set) var toast: ToastState?
    /// 첨부 받기·캐시
    let attachments: AttachmentLoader
    /// 동기화 대기 다시 읽기 간격 (데스크 2초, 테스트는 짧게)
    var syncPollInterval: Duration = .seconds(2)

    /// 인박스 머리의 서버 연결 점 (데스크 상단 서버 상태 캡슐)
    @Published private(set) var serverState: ServerState = .checking

    // 외부 알림 묶음 (크몽·숨고, 관리자만). 데스크처럼 열린 묶음 목록 · 연 묶음 · 그 상세
    @Published private(set) var externalThreads: [ExternalThread] = []
    @Published var selectedExternal: Int?
    @Published private(set) var externalDetail: ExternalThreadDetail?
    @Published private(set) var externalDetailLoading = false
    // 보낼 문구 승인 대기열 (관리자만). AI 가 올린 문구 — 보내기·고치기·버리기는 사람이 누를 때만 (Core/SendQueue.swift)
    @Published var sendQueue: [SendQueueItem] = []
    @Published var sendQueueSendEnabled = false
    /// 더보기의 '외부 알림 묶음' → 인박스 목록 채널을 외부로 바꿔 달라는 요청 (목록이 꺼내 쓴다)
    @Published var inboxChannelRequest: MessageChannel?

    init(api: APIClient = APIClient(), attachments: AttachmentLoader? = nil) {
        self.api = api
        self.attachments = attachments ?? AttachmentLoader(api: api)
    }

    // MARK: 토스트 (데스크 showToast 와 같은 표시 시간)

    private var toastTask: Task<Void, Never>?

    func showToast(_ message: String, style: ToastStyle = .success) {
        toastTask?.cancel()
        toast = ToastState(message: message, style: style)
        // 진행 중 알림은 결과 알림이 덮을 때까지 남긴다 (최대 60초)
        let millis: UInt64 = style == .loading ? 60_000 : (style == .error ? 3_500 : 2_200)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: millis * 1_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func hideToast() {
        toastTask?.cancel()
        toast = nil
    }

    var isAdmin: Bool { user?.role == "admin" }

    // MARK: 로그인

    func restore() async {
        defer { restoring = false }
        do {
            user = try await api.get(Identity.self, "/api/auth/me").user
            setServerState(.connected)
            await loadRooms()
        } catch {
            setServerState(ServerState.from(error))
            if (error as? APIError) == .unauthorized {
                user = nil
                // 만료된 세션으로 켠 경우에도 고객 사진이 기기에 남지 않게 첨부 캐시를 지운다
                attachments.clearAll()
                // 서버에는 닿았으니 예전 연결 오류 문구는 지운다
                clearIssue()
            } else {
                // 네트워크 오류로는 로그아웃하지 않는다. 처음 실행이라 user 가 nil 이면 로그인 화면에 오류가 보인다
                issue = error.localizedDescription
            }
        }
    }

    func login(username: String, password: String) async {
        do {
            _ = try await api.data("/api/auth/login", body: ["username": username, "password": password, "rememberMe": true])
            clearIssue()
            await restore()
        } catch {
            // 로그인 요청의 401 은 세션 만료가 아니라 아이디·비밀번호 오류다
            issue = (error as? APIError) == .unauthorized
                ? "아이디 또는 비밀번호를 확인해 주세요."
                : error.localizedDescription
        }
    }

    func logout() async {
        _ = try? await api.data("/api/auth/logout", body: [:])
        // 서버 요청이 실패해도 기기에 남은 세션 쿠키는 지운다
        let storage = HTTPCookieStorage.shared
        for cookie in storage.cookies ?? [] where cookie.name == "kakao_team_session" {
            storage.deleteCookie(cookie)
        }
        user = nil
        rooms = []
        entries = []
        hasMore = false
        totalMessages = 0
        syncPending = false
        clearIssue()
        currentRoomID = nil
        stopSyncPoll()
        resetNavigation()
        // 고객 사진·파일이 기기에 남지 않게 첨부 캐시도 지운다
        attachments.clearAll()
    }

    /// 값이 같아도 @Published 는 화면을 다시 그리므로 비어 있지 않을 때만 비운다
    private func clearIssue() {
        if !issue.isEmpty { issue = "" }
    }

    private func handle(_ error: Error) {
        if (error as? APIError) == .unauthorized {
            user = nil
            rooms = []
            entries = []
            hasMore = false
            totalMessages = 0
            syncPending = false
            currentRoomID = nil
            stopSyncPoll()
            resetNavigation()
            attachments.clearAll()
            return
        }
        issue = error.localizedDescription
    }

    // MARK: 방·메시지

    func loadRooms() async {
        do {
            let list = try await api.get([Room].self, "/api/chats")
            // 그사이 로그아웃했거나(세션 만료 포함) 취소됐으면 비운 목록을 되살리지 않는다
            guard user != nil, !Task.isCancelled else { return }
            rooms = list
            roomsVersion &+= 1
            setServerState(.connected)
            clearIssue()
        } catch {
            guard !Task.isCancelled else { return }
            setServerState(ServerState.from(error))
            handle(error)
        }
    }

    private func setServerState(_ state: ServerState) {
        if serverState != state { serverState = state }
    }

    /// 서버 상태 점을 누르면 다시 확인한다 (데스크 새로고침 버튼: 핑 → 목록). 결과는 토스트로
    func pingServer() async {
        setServerState(.checking)
        do {
            _ = try await api.data("/api/auth/me", timeout: 10)
            setServerState(.connected)
            await loadRooms()
        } catch {
            setServerState(ServerState.from(error))
            if (error as? APIError) == .unauthorized { handle(error); return }
        }
        showToast(serverState.statusText, style: serverState.connected ? .success : .error)
    }

    static func messagesPath(room: Room, before: Entry?, limit: Int, sync: Bool = true) -> String {
        var items = [
            URLQueryItem(name: "paginated", value: "1"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "chatId", value: room.id),
            URLQueryItem(name: "memberCount", value: String(room.member_count)),
        ]
        if let before {
            items.append(URLQueryItem(name: "beforeTimestamp", value: before.timestamp))
            items.append(URLQueryItem(name: "beforeId", value: before.id))
        }
        // 동기화 대기 다시 읽기는 서버에 새 동기화를 시키지 않는다 (데스크 sync=0, 맨 끝)
        if !sync { items.append(URLQueryItem(name: "sync", value: "0")) }
        return "/api/messages?" + query(items)
    }

    static func query(_ items: [URLQueryItem]) -> String { ChatPaths.query(items) }

    /// 처음 열기·새로고침: 최근 100개. older=true: 맨 위 메시지 이전 300개를 앞에 붙인다.
    /// 새로고침은 이미 불러온 더 오래된 메시지를 지우지 않고 새 페이지를 뒤에 합친다
    func loadMessages(room: Room, older: Bool = false, sync: Bool = true) async {
        if older {
            guard !loadingOlder else { return }
            loadingOlder = true
        } else if currentRoomID != room.id {
            currentRoomID = room.id
            entries = []
            hasMore = false
            totalMessages = 0
            syncPending = false
            stopSyncPoll()
        }
        defer { if older { loadingOlder = false } }
        do {
            let path = Self.messagesPath(room: room, before: older ? entries.first : nil, limit: older ? 300 : 100, sync: sync)
            let page = try await api.get(MessagePage.self, path)
            guard currentRoomID == room.id, !Task.isCancelled else { return }
            if older {
                let known = Set(entries.map(\.id))
                let merged = page.messages.filter { !known.contains($0.id) } + entries
                if merged != entries { entries = merged }
                if hasMore != page.hasMore { hasMore = page.hasMore }
            } else {
                apply(refresh: page)
            }
            let total = max(page.total ?? entries.count, entries.count)
            if totalMessages != total { totalMessages = total }
            let pending = page.syncPending ?? false
            if syncPending != pending { syncPending = pending }
            if !older { scheduleSyncPoll(room) }
            clearIssue()
        } catch {
            guard currentRoomID == room.id, !Task.isCancelled else { return }
            handle(error)
        }
    }

    /// 새로고침 결과 반영. 경계(새 페이지 첫 메시지)보다 오래된 기존 메시지는 남긴다
    private func apply(refresh page: MessagePage) {
        guard let boundary = page.messages.first, !entries.isEmpty else {
            if !page.messages.isEmpty || entries.isEmpty {
                if page.messages != entries { entries = page.messages }
                if hasMore != page.hasMore { hasMore = page.hasMore }
            }
            return
        }
        let kept: [Entry]
        if let index = entries.firstIndex(where: { $0.id == boundary.id }) {
            kept = Array(entries[..<index])
        } else if let cut = boundary.date {
            kept = entries.filter { ($0.date ?? .distantFuture) < cut }
        } else {
            kept = entries.filter { $0.timestamp < boundary.timestamp }
        }
        let pageIDs = Set(page.messages.map(\.id))
        // 서버가 지워졌다고 알려 준 메시지는 남겨 둔 이전 메시지에서도 뺀다 (데스크와 같음)
        let deletedIDs = Set(page.deletedMessageIds ?? [])
        let merged = kept.filter { !pageIDs.contains($0.id) && !deletedIDs.contains($0.id) } + page.messages
        if merged != entries { entries = merged }
        let more = kept.isEmpty ? page.hasMore : hasMore
        if hasMore != more { hasMore = more }
    }

    // MARK: 동기화 대기 (데스크 scheduleSyncPoll)
    // 서버가 카카오 원본 동기화를 아직 하는 중이면(syncPending) 2초마다 sync=0 으로 다시 읽어 결과를 받는다. 최대 30회

    private var syncPollTask: Task<Void, Never>?
    private var syncPollRoom: String?
    private(set) var syncPollCount = 0

    private func scheduleSyncPoll(_ room: Room) {
        guard syncPending else { stopSyncPoll(); return }
        if syncPollRoom != room.id { syncPollRoom = room.id; syncPollCount = 0 }
        syncPollCount += 1
        guard syncPollCount <= 30 else { syncPending = false; return }
        syncPollTask?.cancel()
        let interval = syncPollInterval
        syncPollTask = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self, self.currentRoomID == room.id else { return }
            await self.loadMessages(room: room, sync: false)
        }
    }

    private func stopSyncPoll() {
        syncPollTask?.cancel()
        syncPollTask = nil
        syncPollRoom = nil
        syncPollCount = 0
    }

    // MARK: 특정 메시지로 이동 (인용·검색 결과, 데스크 loadAround)

    /// 화면에 없으면 앞뒤 60개를 받아 합친다. 찾았으면 true
    func loadAround(room: Room, messageId: String) async -> Bool {
        if entries.contains(where: { $0.id == messageId }) { return true }
        struct ContextResp: Decodable { let messages: [Entry] }
        do {
            let resp = try await api.get(ContextResp.self, ChatPaths.around(chatId: room.id, messageId: messageId))
            guard currentRoomID == room.id else { return false }
            var merged: [String: Entry] = [:]
            for e in entries { merged[e.id] = e }
            for e in resp.messages { merged[e.id] = e }
            // 떨어진 구간을 합치므로 여기서만 시간순으로 다시 줄 세운다 (데스크와 같음)
            let sorted = merged.values.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
            if sorted != entries { entries = sorted }
            if totalMessages < entries.count { totalMessages = entries.count }
            return entries.contains(where: { $0.id == messageId })
        } catch {
            if (error as? APIError) == .unauthorized { handle(error) } else { showToast(error.localizedDescription, style: .error) }
            return false
        }
    }

    // MARK: 대화 내 검색 · 복사 (데스크 runInChatSearch · copyMessages)

    /// 결과는 시간순 (데스크와 같음)
    func searchInChat(room: Room, query: String) async throws -> (hits: [SearchHit], error: String?) {
        let resp = try await api.get(ChatSearchResponse.self, ChatPaths.search(query: query, chatId: room.id))
        return (resp.messages.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }, resp.error)
    }

    /// 복사할 글과 건수. 없으면 nil. 그사이 방을 옮겼으면 CancellationError
    func exportText(room: Room, all: Bool, days: Int) async throws -> (text: String, count: Int)? {
        let result = try await api.get(ExportResponse.self, ChatPaths.export(chatId: room.id, all: all, days: days))
        guard currentRoomID == room.id else { throw CancellationError() }
        return ChatText.export(loaded: entries, result: result)
    }

    // MARK: 첨부

    /// 전체다운로드 대상: 아직 안 받은 첨부(문자 첨부는 다운로드 폴더로 아직 안 옮긴 것 포함), 최신부터 최대 20개 (데스크와 같음)
    static func bulkDownloadTargets(_ entries: [Entry]) -> [Entry] {
        Array(downloadableEntries(entries).prefix(20))
    }

    static func downloadableEntries(_ entries: [Entry]) -> [Entry] {
        entries
            .filter { $0.hasMedia && ((!$0.isDownloaded && $0.hasDownloadUrl) || $0.smsNeedsDownload) }
            .sorted { $0.timestamp > $1.timestamp }
    }

    /// 받기가 끝난 첨부를 '다운로드됨'으로 표시 (다음 갱신 때 서버 값으로 다시 맞춰진다)
    func updateAttachmentPath(roomId: String, messageId: String, path: String?) {
        guard currentRoomID == roomId, let path, !path.isEmpty,
              let index = entries.firstIndex(where: { $0.id == messageId }),
              entries[index].localFilePath != path else { return }
        entries[index].localFilePath = path
    }

    /// 방을 열 때 최근 사진을 조용히 받는다 (데스크 autoDownloadRecentPhotos). 이미 도는 중이면 그대로 둔다
    private(set) var autoPhotoTask: Task<Void, Never>?
    private var autoPhotoRoom: String?
    /// 작업마다 올리는 번호. 취소된 이전 작업이 끝나며 새 작업 표시를 지우지 않게 자기 번호일 때만 비운다
    private var autoPhotoGeneration = 0
    private var autoTried: Set<String> = []

    /// 최근 30개 중 아직 안 받은 사진 (이미 시도한 것, 이번 세션에 자동 받기가 실패한 것은 뺀다)
    func pendingRecentPhotos() -> [Entry] {
        let chatId = currentRoomID ?? ""
        return Array(entries.suffix(30)).filter {
            $0.isPhoto && !$0.isDownloaded && $0.hasDownloadUrl && !autoTried.contains($0.id)
                && !attachments.autoDownloadFailed(chatId: chatId, messageId: $0.id)
        }
    }

    func startAutoPhotoDownload(room: Room) {
        if autoPhotoTask != nil && autoPhotoRoom == room.id { return }
        guard !pendingRecentPhotos().isEmpty else { return }
        autoPhotoTask?.cancel()
        autoPhotoGeneration &+= 1
        let generation = autoPhotoGeneration
        autoPhotoRoom = room.id
        autoPhotoTask = Task { [weak self] in
            await self?.runAutoPhotoDownload(room: room)
            guard let self, self.autoPhotoGeneration == generation else { return }
            self.autoPhotoTask = nil
            self.autoPhotoRoom = nil
        }
    }

    private func runAutoPhotoDownload(room: Room) async {
        // 최신 사진부터. 받는 동안 목록이 갱신돼도 매번 다시 골라 이어간다
        while let entry = pendingRecentPhotos().last {
            guard !Task.isCancelled, currentRoomID == room.id, user != nil else { return }
            autoTried.insert(entry.id)
            let media = try? await attachments.download(chatId: room.id, messageId: entry.id, timeout: 60)
            if Task.isCancelled {
                // 방을 떠나 끊긴 것은 시도로 치지 않는다 (다시 들어오면 받는다)
                autoTried.remove(entry.id)
                return
            }
            guard let media, media.partial != true else { continue }
            updateAttachmentPath(roomId: room.id, messageId: entry.id, path: media.path)
        }
    }

    // MARK: 방 떠나기

    /// 대화창이 화면에서 사라질 때 (뒤로 가기·다른 화면). 그 방의 동기화 대기 재조회와 자동 사진 받기를 멈춘다.
    /// 다른 방이 이미 시작한 작업은 건드리지 않는다 (방 전환 때 이전 방 onDisappear 가 늦게 올 수 있다)
    func leaveRoom(_ roomId: String) {
        if syncPollRoom == roomId { stopSyncPoll() }
        if autoPhotoRoom == roomId {
            autoPhotoTask?.cancel()
            autoPhotoTask = nil
            autoPhotoRoom = nil
            autoPhotoGeneration &+= 1
        }
    }

    // MARK: 발송 (서버가 send_enabled 와 confirmed 를 둘 다 확인한다. 화면에서 확인창을 거친 뒤에만 부른다)

    static func sendBody(room: Room, text: String) -> [String: Any] {
        ["chatId": room.id, "text": text, "confirmed": true]
    }

    /// failed: 서버가 확실히 거절. unknown: 요청은 나갔는데 응답을 못 받음(서버가 보냈을 수 있어 재시도 금지, 대화 확인)
    func send(room: Room, text: String) async -> SendOutcome {
        guard !sending else { return .failed("발송 중이에요.") }
        sending = true
        defer { sending = false }
        do {
            _ = try await api.data(Self.sendPath, body: Self.sendBody(room: room, text: text), timeout: 75)
            await reloadIfCurrent(room)
            return .sent
        } catch APIError.server(let code, _) where code == 0 || code >= 500 {
            // 5xx·프록시 오류·응답 형식 오류는 서버가 이미 보냈을 수 있다 → 결과 모름
            await reloadIfCurrent(room)
            return .unknown
        } catch let error as APIError {
            handle(error)
            return .failed(error.localizedDescription)
        } catch {
            await reloadIfCurrent(room)
            return .unknown
        }
    }

    // MARK: 메일 방 (데스크 MailFeedView·MailComposerBar)

    func mailItems(room: Room) async -> [MailItem]? {
        try? await api.get(MailListResponse.self, ChatPaths.mailList(chatId: room.id)).items
    }

    func mailPreview(room: Room, replyTo: String?) async throws -> MailPreview {
        try await api.get(MailPreview.self, ChatPaths.mailPreview(chatId: room.id, replyTo: replyTo))
    }

    func mailHTML(room: Room, messageId: String, images: Bool) async throws -> String {
        let data = try await api.data(ChatPaths.mailHTML(chatId: room.id, messageId: messageId, images: images), timeout: 30)
        return String(decoding: data, as: UTF8.self)
    }

    /// 메일 답장. 확인창의 "보내기" 에서만 부른다. 결과 판정은 카톡 발송과 같다 (응답을 못 받으면 결과 모름, 자동 재시도 없음)
    func sendMail(room: Room, text: String, replyToMessageId: String) async -> SendOutcome {
        guard !sending else { return .failed("발송 중이에요.") }
        sending = true
        defer { sending = false }
        let body = ChatPaths.mailReplyBody(chatId: room.id, text: text, replyToMessageId: replyToMessageId)
        do {
            _ = try await api.data(ChatPaths.mailPath, body: body, timeout: 60)
            await reloadIfCurrent(room)
            return .sent
        } catch APIError.server(let code, _) where code == 0 || code >= 500 {
            await reloadIfCurrent(room)
            return .unknown
        } catch let error as APIError {
            handle(error)
            return .failed(error.localizedDescription)
        } catch {
            await reloadIfCurrent(room)
            return .unknown
        }
    }

    /// 발송이 끝난 뒤 다시 읽기. 그사이 다른 방으로 옮겼으면 그 방 화면을 건드리지 않는다
    private func reloadIfCurrent(_ room: Room) async {
        if currentRoomID == room.id { await loadMessages(room: room) }
    }

    // MARK: 탭 사이 이동 (보드·할 일·검색 → 인박스 대화창)

    @Published var selectedTab: MainTab = .inbox
    /// 인박스 NavigationStack 경로
    @Published var inboxPath: [Room] = []
    /// 다른 탭에서 고른 메시지. 대화창이 첫 메시지를 받은 뒤 쓰고 비운다
    @Published var jumpRequest: JumpRequest?
    private var jumpNonce = 0

    /// 방을 인박스 탭 대화창으로 연다. 목록에 없으면 한 번 새로 받아 보고, 그래도 없으면 알린다
    func openRoom(_ chatId: String, messageId: String? = nil) async {
        var room = rooms.first { $0.id == chatId }
        if room == nil {
            await loadRooms()
            room = rooms.first { $0.id == chatId }
        }
        guard let room else {
            showToast("대화방을 찾지 못했습니다", style: .error)
            return
        }
        if let messageId {
            jumpNonce += 1
            jumpRequest = JumpRequest(roomId: room.id, messageId: messageId, nonce: jumpNonce)
        }
        // 외부 묶음 화면이 열려 있으면 닫고 방을 연다 (데스크: 방 선택과 외부 선택은 동시에 잡히지 않음)
        if selectedExternal != nil {
            selectedExternal = nil
            externalDetail = nil
        }
        if inboxPath.last?.id != room.id || inboxPath.count != 1 { inboxPath = [room] }
        selectedTab = .inbox
    }

    /// 이 방에 온 이동 요청을 꺼낸다 (한 번만)
    func takeJump(for roomId: String) -> String? {
        guard let request = jumpRequest, request.roomId == roomId else { return nil }
        jumpRequest = nil
        return request.messageId
    }

    private func resetNavigation() {
        inboxPath = []
        jumpRequest = nil
        selectedTab = .inbox
        externalThreads = []
        selectedExternal = nil
        externalDetail = nil
        externalDetailLoading = false
        inboxChannelRequest = nil
    }

    /// 로그인 만료는 로그아웃 처리 후 다시 던진다
    private func call<T>(_ op: () async throws -> T) async throws -> T {
        do {
            return try await op()
        } catch {
            if (error as? APIError) == .unauthorized { handle(error) }
            throw error
        }
    }

    // MARK: 분류 · 단계 · 수동 대화 (데스크 InboxStore setCategory · move · createManualChat · deleteManualChat)

    func setCategory(_ roomId: String, category: String?) async {
        do {
            _ = try await call { try await api.data(WorkPaths.categorizePath, body: WorkPaths.categorizeBody(chatId: roomId, category: category)) }
            await loadRooms()
            showToast(category == nil ? "분류 해제됨" : "분류 변경됨")
        } catch {
            if (error as? APIError) != .unauthorized { showToast(error.localizedDescription, style: .error) }
        }
    }

    /// 단계 이동. order 가 있으면 같은 단계 안 순서도 바꾼다. 실패(다른 변경 409 등)는 목록을 다시 받은 뒤 오류 띠로 (데스크와 같음)
    func moveStage(_ room: Room, to stage: Stage, order: [Room]? = nil) async {
        // 목록이 그사이 갱신됐으면 최신 revision 으로 보낸다
        let current = rooms.first { $0.id == room.id } ?? room
        do {
            _ = try await call { try await api.data(WorkPaths.boardPath, body: BoardOrder.body(room: current, stage: stage, order: order?.map { $0.id == current.id ? current : $0 })) }
            await loadRooms()
        } catch {
            guard (error as? APIError) != .unauthorized else { return }
            let message = error.localizedDescription
            await loadRooms()
            issue = message
        }
    }

    func createManualChat(_ displayName: String) async {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        struct Created: Decodable { let id: String? }
        do {
            let created = try await call { try await api.post(Created.self, WorkPaths.manualChatPath, body: ["displayName": trimmed]) }
            await loadRooms()
            if let id = created.id { await openRoom(id) }
            showToast("새 대화를 만들었습니다")
        } catch {
            if (error as? APIError) != .unauthorized { issue = error.localizedDescription }
        }
    }

    func deleteManualChat(_ roomId: String) async {
        guard roomId.hasPrefix("manual_") else { return }
        do {
            _ = try await call { try await api.data(WorkPaths.manualChatPath, body: ["chatId": roomId], method: "DELETE") }
            inboxPath.removeAll { $0.id == roomId }
            await loadRooms()
            showToast("수동 대화를 삭제했습니다")
        } catch {
            if (error as? APIError) != .unauthorized { showToast(error.localizedDescription, style: .error) }
        }
    }

    // MARK: 정보 패널 · 할 일 · 검색 (데스크 InspectorView · TasksView · GlobalSearchModal)

    func loadWork(chatId: String) async throws -> WorkResponse {
        try await call { try await api.get(WorkResponse.self, WorkPaths.work(chatId: chatId)) }
    }

    /// 저장하고 서버가 돌려준 최신 할 일(새 revision)을 돌려준다. 다른 변경이 있으면 409 오류 문구가 그대로 던져진다
    func saveWork(chatId: String, work: ChatWork) async throws -> ChatWork {
        try await call { try await api.post(WorkResponse.self, WorkPaths.workPath, body: WorkPaths.workBody(chatId: chatId, work: work)) }.work
    }

    func loadMemo(chatId: String) async throws -> String {
        try await call { try await api.get(MemoResponse.self, WorkPaths.memo(chatId: chatId)) }.content ?? ""
    }

    func saveMemo(chatId: String, content: String) async throws {
        _ = try await call { try await api.data(WorkPaths.memoPath, body: ["chatId": chatId, "content": content]) }
    }

    func loadTasks() async throws -> TasksResponse {
        try await call { try await api.get(TasksResponse.self, "/api/tasks") }
    }

    func globalSearch(_ query: String) async throws -> GlobalSearchResponse {
        try await call { try await api.get(GlobalSearchResponse.self, WorkPaths.globalSearch(query: query)) }
    }

    /// 원문 연결 검색: 이 방 메시지만
    func searchMessages(chatId: String, query: String) async throws -> [SearchHit] {
        try await call { try await api.get(ChatSearchResponse.self, ChatPaths.search(query: query, chatId: chatId)) }.messages
    }

    // MARK: 자동 처리 (데스크 AutoDispatchCard)

    func autoState(room: Room) async throws -> AutoState {
        try await call { try await api.get(AutoState.self, WorkPaths.auto(chatId: room.id)) }
    }

    func updateAuto(room: Room, _ change: [String: Any]) async throws -> AutoState {
        let body = WorkPaths.autoBody(chatId: room.id, change: change, roomName: room.name)
        return try await call { try await api.post(AutoState.self, WorkPaths.autoPath, body: body, timeout: 60) }
    }

    /// 프로젝트 세션에 붙여 넣을 매핑 요청 프롬프트
    func mappingPrompt(room: Room) async throws -> String {
        struct PromptResponse: Decodable { let prompt: String }
        return try await call { try await api.get(PromptResponse.self, WorkPaths.mappingPrompt(chatId: room.id, name: room.name)) }.prompt
    }

    // MARK: 설정 (데스크 DeskSettings. GET member · POST admin)

    /// 설정 화면이 쓰는 키만 남긴다
    func loadSettings() async throws -> [String: String] {
        SettingsPaths.filtered(try await call { try await api.get([String: String].self, SettingsPaths.settingsPath) })
    }

    func saveSettings(_ values: [String: String]) async throws {
        _ = try await call { try await api.data(SettingsPaths.settingsPath, body: values) }
    }

    /// 텔레그램 채팅 ID 감지 (서버가 감지한 값을 바로 저장하고 돌려준다)
    func telegramInit() async throws -> String {
        struct Result: Decodable { let chatId: String }
        return try await call { try await api.post(Result.self, SettingsPaths.telegramInitPath, body: [:]) }.chatId
    }

    /// 테스트 알림. 서버 응답 ok
    func testPush() async throws -> Bool {
        try await call { try await api.post([String: Bool].self, SettingsPaths.testPushPath, body: [:]) }["ok"] == true
    }

    // MARK: 외부 알림 묶음 (데스크 InboxStore loadExternal · loadExternalDetail · completeExternal · mergeExternal · renameExternal)

    /// 열린 묶음 목록. 관리자만 부른다. 실패는 오류 띠 대신 토스트로만 (카톡 목록은 건드리지 않음)
    func loadExternal() async {
        guard isAdmin else {
            if !externalThreads.isEmpty { externalThreads = [] }
            return
        }
        do {
            let list = try await call { try await api.get(ExternalThreadList.self, ExternalPaths.path) }
            if list.threads != externalThreads { externalThreads = list.threads }
        } catch {
            if !Task.isCancelled && (error as? APIError) != .unauthorized {
                showToast("외부 알림을 불러오지 못했습니다: \(error.localizedDescription)", style: .error)
            }
        }
    }

    func selectExternal(_ id: Int) {
        if selectedExternal != id { externalDetail = nil }
        selectedExternal = id
    }

    /// 묶음 상세. 응답이 오는 사이 다른 묶음을 고르면 버린다. 묶음이 사라졌으면(404) 선택을 풀고 목록을 다시 읽는다
    func loadExternalDetail(_ id: Int, showSpinner: Bool = false) async {
        guard isAdmin else { return }
        if showSpinner { externalDetailLoading = true }
        defer { if selectedExternal == id { externalDetailLoading = false } }
        do {
            let detail = try await call { try await api.get(ExternalThreadDetail.self, ExternalPaths.detail(id)) }
            guard selectedExternal == id, !Task.isCancelled else { return }
            externalDetail = detail
        } catch {
            guard selectedExternal == id, !Task.isCancelled, (error as? APIError) != .unauthorized else { return }
            if let api = error as? APIError, case .server(404, _) = api {
                selectedExternal = nil
                externalDetail = nil
                await loadExternal()
            } else {
                showToast("외부 알림을 불러오지 못했습니다: \(error.localizedDescription)", style: .error)
            }
        }
    }

    /// 완료 처리. 연 묶음을 완료했으면 목록의 다음 묶음을 연다 (없으면 목록으로)
    func completeExternal(_ id: Int) async {
        do {
            _ = try await call { try await api.data(ExternalPaths.path, body: ExternalPaths.completeBody(id)) }
            let wasSelected = selectedExternal == id
            let oldIndex = externalThreads.firstIndex { $0.id == id }
            await loadExternal()
            if wasSelected && selectedExternal == id {
                if let next = ExternalPaths.next(after: id, oldIndex: oldIndex, remaining: externalThreads) {
                    selectExternal(next)
                } else {
                    selectedExternal = nil
                    externalDetail = nil
                }
            }
            showToast("완료 처리했습니다")
        } catch {
            if (error as? APIError) != .unauthorized { showToast(error.localizedDescription, style: .error) }
        }
    }

    /// 고른 묶음들(sourceIds)의 메시지를 target 으로 옮긴다. 합친 뒤 target 을 연다
    func mergeExternal(into targetId: Int, from sourceIds: [Int]) async {
        let sources = sourceIds.filter { $0 != targetId }
        guard !sources.isEmpty else { return }
        do {
            _ = try await call { try await api.data(ExternalPaths.path, body: ExternalPaths.mergeBody(targetId: targetId, sourceIds: sources)) }
            await loadExternal()
            selectExternal(targetId)
            await loadExternalDetail(targetId)
            showToast("묶음을 합쳤습니다")
        } catch {
            if (error as? APIError) != .unauthorized { showToast(error.localizedDescription, style: .error) }
        }
    }

    /// 제목 바꾸기 (고객 이름을 달아 구분하는 용도). 빈 제목은 보내지 않는다
    func renameExternal(_ id: Int, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try await call { try await api.data(ExternalPaths.path, body: ExternalPaths.renameBody(id, title: trimmed)) }
            await loadExternal()
            if selectedExternal == id { await loadExternalDetail(id) }
            showToast("제목을 바꿨습니다")
        } catch {
            if (error as? APIError) != .unauthorized { showToast(error.localizedDescription, style: .error) }
        }
    }

    // MARK: 대화 복원 (데스크 RestoreChatSheet, admin)

    /// 붙여넣은 크몽 대화를 복원하고 복원한 메시지 수를 돌려준다.
    /// '교체'는 이전 메시지가 남아 보이지 않게 이 방 화면을 비운 뒤 다시 읽는다
    func restoreChat(room: Room, rawText: String, mode: String) async throws -> Int {
        struct Resp: Decodable { let count: Int; let skipped: Int? }
        let res = try await call { try await api.post(Resp.self, RestorePaths.path, body: RestorePaths.body(chatId: room.id, rawText: rawText, mode: mode), timeout: 60) }
        if currentRoomID == room.id {
            if mode == "replace" {
                entries = []
                hasMore = false
                totalMessages = 0
            }
            await loadMessages(room: room)
        }
        return res.count
    }
}
