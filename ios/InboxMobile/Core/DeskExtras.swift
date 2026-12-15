import Foundation

// 4번 묶음: 설정 · 단계 색 · 외부 알림 묶음 · 대화 복원 · 웹 페이지 · 서버 상태 (데스크와 같은 API·문구)

// MARK: 단계 색 (데스크 Models.swift StageColors: 이 기기 UserDefaults 에만 저장, 같은 키·같은 형식)

/// 화면(메인 스레드)에서만 읽고 바꾼다
final class StageColors: ObservableObject {
    static let shared = StageColors()
    static let key = "desk.stageColors"

    @Published private(set) var overrides: [String: UInt32] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.dictionary(forKey: Self.key) as? [String: Int] {
            overrides = saved.mapValues { UInt32(truncatingIfNeeded: $0) }
        }
    }

    /// 사용자가 바꾼 색이 있으면 그 색, 없으면 기본색
    func hex(for stage: Stage) -> UInt32 {
        overrides[stage.rawValue] ?? stage.defaultColorHex
    }

    /// r·g·b 는 0~1 (sRGB)
    func set(red: Double, green: Double, blue: Double, for stage: Stage) {
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        overrides[stage.rawValue] = (byte(red) << 16) | (byte(green) << 8) | byte(blue)
        persist()
    }

    func resetAll() {
        overrides = [:]
        persist()
    }

    private func persist() {
        defaults.set(overrides.mapValues { Int($0) }, forKey: Self.key)
    }
}

// MARK: 설정 (데스크 DeskSettings)

enum SettingsPaths {
    static let settingsPath = "/api/settings"
    static let telegramInitPath = "/api/telegram/init"
    static let testPushPath = "/api/test-push"

    /// 데스크 설정 화면이 읽고 저장하는 키 (이 밖의 서버 키는 건드리지 않는다)
    static let allowed = [
        "send_enabled", "worker_enabled", "poll_interval_sec", "telegram_enabled", "telegram_bot_token",
        "telegram_chat_id", "app_url", "external_notify_enabled", "auto_dispatch_enabled",
    ]

    static func filtered(_ settings: [String: String]) -> [String: String] {
        settings.filter { allowed.contains($0.key) }
    }
}

// MARK: 외부 알림 묶음 (크몽·숨고, 관리자 전용 /api/external — 데스크 Models.swift 와 같은 키)

struct ExternalThread: Decodable, Identifiable, Equatable {
    let id: Int
    let threadKey: String
    let channel: String
    let chatId: String?
    let title: String
    let actionable: Bool
    let status: String
    let firstAt: String
    let lastAt: String
    let doneAt: String?
    let notified: Bool
    let messageCount: Int
    let preview: String

    var channelLabel: String {
        switch channel {
        case "kmong": return "크몽"
        case "soomgo": return "숨고"
        default: return channel
        }
    }

    /// 채널 아이콘 (SF Symbols 글자 원형)
    var channelSymbol: String {
        switch channel {
        case "kmong": return "k.circle.fill"
        case "soomgo": return "s.circle.fill"
        default: return "bell.fill"
        }
    }

    var safeTitle: String { title.isEmpty ? channelLabel : title }

    /// 사이트 메시지함 주소. 답장은 사람이 사이트에서 직접 한다
    var siteURL: URL? { ExternalPaths.siteURL(channel) }
}

struct ExternalThreadList: Decodable {
    let threads: [ExternalThread]
}

struct ExternalMessage: Decodable, Identifiable, Equatable {
    let id: Int
    let threadId: Int
    let recId: Int
    let body: String
    let at: String

    /// 오늘은 시:분, 그 전은 월/일 시:분 (데스크 displayDateTime)
    var displayDateTime: String {
        guard let date = DateText.parse(at) else { return String(at.prefix(16)) }
        if Calendar.current.isDateInToday(date) { return DateText.time.string(from: date) }
        return DateText.shortDate.string(from: date) + " " + DateText.time.string(from: date)
    }
}

struct ExternalThreadDetail: Decodable {
    let thread: ExternalThread
    let messages: [ExternalMessage]
}

enum ExternalPaths {
    static let path = "/api/external"

    static func detail(_ id: Int) -> String { "\(path)?id=\(id)" }

    static func completeBody(_ id: Int) -> [String: Any] { ["id": id, "status": "done"] }

    static func mergeBody(targetId: Int, sourceIds: [Int]) -> [String: Any] {
        ["action": "merge", "targetId": targetId, "sourceIds": sourceIds]
    }

    static func renameBody(_ id: Int, title: String) -> [String: Any] {
        ["action": "rename", "id": id, "title": title]
    }

    static func siteURL(_ channel: String) -> URL? {
        switch channel {
        case "kmong": return URL(string: "https://kmong.com/inboxes")
        case "soomgo": return URL(string: "https://soomgo.com/pro/chats")
        default: return nil
        }
    }

    /// 방 목록 검색어로 묶음 거르기 (제목·미리보기)
    static func filter(_ threads: [ExternalThread], query: String) -> [ExternalThread] {
        threads.filter {
            query.isEmpty || $0.safeTitle.localizedCaseInsensitiveContains(query) ||
                $0.preview.localizedCaseInsensitiveContains(query)
        }
    }

    /// 합치기 후보: 같은 채널의 다른 열린 묶음 (서버도 같은 채널만 합친다)
    static func mergeCandidates(_ threads: [ExternalThread], target: ExternalThread) -> [ExternalThread] {
        threads.filter { $0.id != target.id && $0.channel == target.channel }
    }

    /// 완료한 묶음 다음에 열 묶음 (데스크 completeExternal: 같은 자리, 끝이면 마지막). 없으면 nil
    static func next(after id: Int, oldIndex: Int?, remaining threads: [ExternalThread]) -> Int? {
        let rest = threads.filter { $0.id != id }
        guard !rest.isEmpty else { return nil }
        return rest[min(oldIndex ?? 0, rest.count - 1)].id
    }
}

// MARK: 대화 복원 (데스크 RestoreChatSheet)

enum RestorePaths {
    static let path = "/api/parse-kmong"

    /// mode: "append"(마지막 메시지 이후 이어붙이기) · "replace"(기존 메시지 교체)
    static func body(chatId: String, rawText: String, mode: String) -> [String: Any] {
        ["chatId": chatId, "rawText": rawText, "mode": mode]
    }
}

// MARK: 웹 페이지 (데스크 WorkspacePage: 요청 목록 · 내 계정 · 팀 관리)

enum WorkspaceWebPage: String, Identifiable, CaseIterable {
    case requests = "요청 목록"
    case account = "내 계정"
    case admin = "팀 관리"

    var id: String { rawValue }
    var title: String { rawValue }

    var path: String {
        switch self {
        case .requests: return "/requests"
        case .account: return "/account"
        case .admin: return "/admin"
        }
    }

    /// 데스크 … 메뉴: 팀 관리는 관리자만, 요청 목록·내 계정은 모두
    var adminOnly: Bool { self == .admin }

    func url(baseURL: String) -> URL? { URL(string: baseURL + path) }
}

/// 웹 페이지 안 이동 판정 (데스크 WorkspacePage.Coordinator)
enum WebNavigation: Equatable {
    case allow
    case cancel
    /// 인박스 첫 화면(/?chat=)으로 가려는 이동 → 앱의 그 방을 연다 (방 번호 없으면 시트만 닫는다)
    case openRoom(String?)

    static func decide(_ url: URL?, baseURL: String) -> WebNavigation {
        guard let url, let base = URL(string: baseURL),
              url.scheme == base.scheme, url.host == base.host, url.port == base.port else { return .cancel }
        if url.path == "/" || url.path.isEmpty {
            let chat = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "chat" }?.value
            return .openRoom(chat)
        }
        return .allow
    }
}

// MARK: 서버 상태 (데스크 상단 서버 상태 캡슐. LaunchAgent 재시작은 맥 전용이라 없음)

enum ServerState: Equatable {
    case checking, connected, disconnected

    var connected: Bool { self == .connected }

    var statusText: String {
        switch self {
        case .checking: return "맥 서버 확인 중"
        case .connected: return "맥 서버 연결됨"
        case .disconnected: return "맥 서버 연결 끊김"
        }
    }

    /// 서버 응답(4xx 포함)을 받았으면 연결됨. 네트워크 오류·5xx·응답 없음은 끊김
    static func from(_ error: Error) -> ServerState {
        if let api = error as? APIError {
            switch api {
            case .unauthorized, .forbidden: return .connected
            case .badPath: return .disconnected
            case .server(let code, _): return (400..<500).contains(code) ? .connected : .disconnected
            }
        }
        return .disconnected
    }
}
