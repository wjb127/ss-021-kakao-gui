import Foundation

@MainActor
final class MobileStore: ObservableObject {
    static let sendPath = "/api/send-message"

    let api: APIClient
    @Published var user: Identity.User?
    @Published var restoring = true
    @Published var rooms: [Room] = []
    @Published var entries: [Entry] = []
    @Published var hasMore = false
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
            user = nil
        }
    }

    func login(username: String, password: String) async {
        do {
            _ = try await api.data("/api/auth/login", body: ["username": username, "password": password, "rememberMe": true])
            issue = ""
            await restore()
        } catch {
            issue = error.localizedDescription
        }
    }

    func logout() async {
        _ = try? await api.data("/api/auth/logout", body: [:])
        user = nil
        rooms = []
        entries = []
    }

    private func handle(_ error: Error) {
        if (error as? APIError) == .unauthorized {
            user = nil
            return
        }
        issue = error.localizedDescription
    }

    // MARK: 방·메시지

    func loadRooms() async {
        do {
            rooms = try await api.get([Room].self, "/api/chats")
            issue = ""
        } catch {
            handle(error)
        }
    }

    static func messagesPath(room: Room, before: Entry?, limit: Int) -> String {
        var parts = URLComponents()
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
        parts.queryItems = items
        // URLComponents 는 '+' 를 그대로 두므로 직접 바꾼다 (서버에서 공백으로 풀리지 않게)
        let query = (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return "/api/messages?" + query
    }

    /// 처음 열기·새로고침: 최근 100개. older=true: 맨 위 메시지 이전 300개를 앞에 붙인다
    func loadMessages(room: Room, older: Bool = false) async {
        do {
            let path = Self.messagesPath(room: room, before: older ? entries.first : nil, limit: older ? 300 : 100)
            let page = try await api.get(MessagePage.self, path)
            let sorted = page.messages.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
            if older {
                let known = Set(entries.map(\.id))
                entries = sorted.filter { !known.contains($0.id) } + entries
            } else {
                entries = sorted
            }
            hasMore = page.hasMore
            issue = ""
        } catch {
            handle(error)
        }
    }

    // MARK: 발송 (서버가 send_enabled 와 confirmed 를 둘 다 확인한다. 화면에서 확인창을 거친 뒤에만 부른다)

    static func sendBody(room: Room, text: String) -> [String: Any] {
        ["chatId": room.id, "text": text, "confirmed": true]
    }

    func send(room: Room, text: String) async throws {
        _ = try await api.data(Self.sendPath, body: Self.sendBody(room: room, text: text), timeout: 75)
        await loadMessages(room: room)
    }

    // MARK: 자동 처리

    func autoState(room: Room) async -> AutoState? {
        let id = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
        do {
            return try await api.get(AutoState.self, "/api/auto-dispatch?chatId=\(id)")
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
