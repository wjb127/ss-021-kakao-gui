import Foundation

/// 발송 결과. unknown 은 서버가 보냈는지 알 수 없는 경우라 화면에서 재시도 대신 대화를 확인하게 한다
enum SendOutcome: Equatable { case sent, failed(String), unknown }

@MainActor
final class MobileStore: ObservableObject {
    static let sendPath = "/api/send-message"

    let api: APIClient
    @Published var user: Identity.User?
    @Published var restoring = true
    @Published var rooms: [Room] = []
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

    init(api: APIClient = APIClient()) {
        self.api = api
    }

    var isAdmin: Bool { user?.role == "admin" }

    // MARK: 로그인

    func restore() async {
        defer { restoring = false }
        do {
            user = try await api.get(Identity.self, "/api/auth/me").user
            await loadRooms()
        } catch {
            if (error as? APIError) == .unauthorized {
                user = nil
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
            return
        }
        issue = error.localizedDescription
    }

    // MARK: 방·메시지

    func loadRooms() async {
        do {
            rooms = try await api.get([Room].self, "/api/chats")
            roomsVersion &+= 1
            clearIssue()
        } catch {
            handle(error)
        }
    }

    static func messagesPath(room: Room, before: Entry?, limit: Int) -> String {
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
        return "/api/messages?" + query(items)
    }

    private static func query(_ items: [URLQueryItem]) -> String {
        var parts = URLComponents()
        parts.queryItems = items
        // URLComponents 는 '+' 를 그대로 두므로 직접 바꾼다 (서버에서 공백으로 풀리지 않게)
        return (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    /// 처음 열기·새로고침: 최근 100개. older=true: 맨 위 메시지 이전 300개를 앞에 붙인다.
    /// 새로고침은 이미 불러온 더 오래된 메시지를 지우지 않고 새 페이지를 뒤에 합친다
    func loadMessages(room: Room, older: Bool = false) async {
        if older {
            guard !loadingOlder else { return }
            loadingOlder = true
        } else if currentRoomID != room.id {
            currentRoomID = room.id
            entries = []
            hasMore = false
            totalMessages = 0
            syncPending = false
        }
        defer { if older { loadingOlder = false } }
        do {
            let path = Self.messagesPath(room: room, before: older ? entries.first : nil, limit: older ? 300 : 100)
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

    /// 발송이 끝난 뒤 다시 읽기. 그사이 다른 방으로 옮겼으면 그 방 화면을 건드리지 않는다
    private func reloadIfCurrent(_ room: Room) async {
        if currentRoomID == room.id { await loadMessages(room: room) }
    }

    // MARK: 자동 처리

    func autoState(room: Room) async -> AutoState? {
        let path = "/api/auto-dispatch?" + Self.query([URLQueryItem(name: "chatId", value: room.id)])
        do {
            return try await api.get(AutoState.self, path)
        } catch {
            handle(error)
            return nil
        }
    }

    func updateAuto(room: Room, _ change: [String: Any]) async -> AutoState? {
        var body = change
        body["chatId"] = room.id
        body["roomName"] = room.name
        do {
            return try await api.post(AutoState.self, "/api/auto-dispatch", body: body, timeout: 30)
        } catch {
            handle(error)
            return nil
        }
    }
}
