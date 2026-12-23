import SwiftUI
import AppKit

enum WorkspaceTab: String, CaseIterable {
    case inbox = "인박스"
    case board = "보드"
    case tasks = "오늘 할 일"
}

enum Stage: String, CaseIterable, Codable {
    case new, progress, implemented, reviewed, payment, answered

    var title: String {
        switch self {
        case .new: return "응대필요"
        case .progress: return "구현진행중"
        case .implemented: return "작업완료"
        case .reviewed: return "검수완료"
        case .payment: return "결제필요"
        case .answered: return "응대완료"
        }
    }

    // 기본 단계 색상
    var defaultColorHex: UInt32 {
        switch self {
        case .new: return 0xDC2626
        case .progress: return 0x6366F1
        case .implemented: return 0x0EA5E9
        case .reviewed: return 0x16A34A
        case .payment: return 0xD97706
        case .answered: return 0x6B7280
        }
    }

    // 사용자가 설정에서 바꾼 색상이 있으면 그 색, 없으면 기본색
    var accentColor: Color {
        Color(hex: StageColors.shared.hex(for: self))
    }
}

// 단계별 색상 설정 (이 맥에만 저장, UserDefaults)
final class StageColors: ObservableObject {
    static let shared = StageColors()
    @Published private(set) var overrides: [String: UInt32] = [:]
    private let key = "desk.stageColors"

    private init() {
        if let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] {
            overrides = saved.mapValues { UInt32(truncatingIfNeeded: $0) }
        }
    }

    func hex(for stage: Stage) -> UInt32 {
        overrides[stage.rawValue] ?? stage.defaultColorHex
    }

    func set(_ color: Color, for stage: Stage) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        let r = UInt32((rgb.redComponent * 255).rounded())
        let g = UInt32((rgb.greenComponent * 255).rounded())
        let b = UInt32((rgb.blueComponent * 255).rounded())
        overrides[stage.rawValue] = (r << 16) | (g << 8) | b
        persist()
    }

    func resetAll() {
        overrides = [:]
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(overrides.mapValues { Int($0) }, forKey: key)
    }
}

struct Board: Decodable, Equatable {
    let stage: String
    let revision: Int
    let position: Double?
}

struct Room: Decodable, Identifiable, Equatable {
    let id: String
    let display_name: String
    let board: Board?
    let category: String?
    let member_count: Int
    let unread_count: Int
    let last_message_at: String?
    let last_message_preview: String?

    var safeName: String {
        if display_name.isEmpty || display_name == "(unknown)" {
            return "(멤버 \(member_count)명)"
        }
        return display_name
    }

    /// 연락이 들어온 채널: 문자 방 · 붙여넣은 크몽 수동 대화(외부) · 그 밖은 카카오톡
    var channel: MessageChannel {
        if id.hasPrefix("manual_sms_") { return .sms }
        if id.hasPrefix("manual_mail_") { return .mail }
        if id.hasPrefix("manual_tg_") { return .telegram }
        if id.hasPrefix("manual_kmong_") { return .kmong }
        if id.hasPrefix("manual_") { return .external }
        return .kakao
    }

    var avatarLetter: String {
        if display_name.isEmpty || display_name == "(unknown)" {
            return "#"
        }
        return String(display_name.prefix(1))
    }

    var stageEnum: Stage {
        Stage(rawValue: board?.stage ?? "new") ?? .new
    }

    var categoryLabel: String? {
        switch category {
        case "client": return "고객"
        case "casual": return "잡담"
        case "bot": return "봇"
        default: return nil
        }
    }

    var relativeTime: String {
        guard let iso = last_message_at, !iso.isEmpty else { return "" }
        guard let date = DateParsing.parseISO(iso) else { return String(iso.prefix(10)) }
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return DateParsing.timeFormatter.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return "어제"
        }
        return DateParsing.shortDateFormatter.string(from: date)
    }
}

// 외부 알림 묶음 (크몽·숨고). /api/external 응답과 키가 같아야 한다 (lib/types.ts ExternalThread)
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

    // 채널 아이콘 (SF Symbols 글자 원형)
    var channelSymbol: String {
        switch channel {
        case "kmong": return "k.circle.fill"
        case "soomgo": return "s.circle.fill"
        default: return "bell.fill"
        }
    }

    var channelColor: Color {
        switch channel {
        case "kmong": return Color(hex: 0xD97706)
        case "soomgo": return Color(hex: 0x0D9488)
        default: return CraftTheme.textSecondary
        }
    }

    var safeTitle: String {
        title.isEmpty ? channelLabel : title
    }

    var relativeTime: String {
        guard let date = DateParsing.parseISO(lastAt) else { return String(lastAt.prefix(10)) }
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return DateParsing.timeFormatter.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return "어제"
        }
        return DateParsing.shortDateFormatter.string(from: date)
    }
}

struct ExternalThreadList: Decodable {
    let threads: [ExternalThread]
}

// 외부 묶음 안의 받은 메시지 (GET /api/external?id= 의 messages, lib/types.ts ExternalMessage)
struct ExternalMessage: Decodable, Identifiable, Equatable {
    let id: Int
    let threadId: Int
    let recId: Int
    let body: String
    let at: String

    var displayDateTime: String {
        guard let date = DateParsing.parseISO(at) else { return String(at.prefix(16)) }
        if Calendar.current.isDateInToday(date) {
            return DateParsing.timeFormatter.string(from: date)
        }
        return DateParsing.shortDateFormatter.string(from: date) + " " + DateParsing.timeFormatter.string(from: date)
    }
}

struct ExternalThreadDetail: Decodable {
    let thread: ExternalThread
    let messages: [ExternalMessage]
}

struct Entry: Decodable, Identifiable, Equatable {
    let id: String
    let chat_id: String?
    let sender_id: String?
    struct Quote: Decodable, Equatable {
        let messageId: String
        let text: String
        let senderName: String?
    }
    struct Attachment: Decodable, Equatable {
        let name: String?
        let url: String?
        let imageUrls: [String]?
        let thumbnailUrl: String?
        let thumbnailUrls: [String]?
        let mt: String?
    }
    let reply: Quote?
    let attachment: Attachment?
    let is_edited: Bool?
    var localFilePath: String?
    let is_deleted: Bool?
    let sender_name: String?
    let text: String
    let is_from_me: Bool
    let timestamp: String
    let type: String

    var isPhoto: Bool {
        ["photo", "image", "multi_photo"].contains(type)
        || !(attachment?.imageUrls ?? []).isEmpty
        || attachment?.mt?.hasPrefix("image/") == true
        || ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp"].contains(
            URL(fileURLWithPath: attachment?.name ?? localFilePath ?? "").pathExtension.lowercased()
        )
    }

    var hasMedia: Bool {
        isPhoto || ["file", "video", "audio"].contains(type) || attachment?.url != nil || localFilePath != nil
    }

    /// 문자 방 첨부: 수집기 사본이 있어 말풍선에 바로 보이고, '다운로드'로 다운로드 폴더에 복사한다
    var isSmsAttachment: Bool {
        (chat_id ?? "").hasPrefix("manual_sms_") && !(localFilePath ?? "").isEmpty
    }

    /// 다운로드 폴더(~/Downloads/kakao-inbox)로 아직 안 옮긴 문자 첨부
    var smsNeedsDownload: Bool {
        isSmsAttachment && (localFilePath ?? "").contains("/.kakaocli/sms-attachments/")
    }

    var hasDownloadUrl: Bool {
        if isSmsAttachment { return true }
        if let url = attachment?.url, !url.isEmpty { return true }
        if let urls = attachment?.imageUrls, !urls.isEmpty { return true }
        return false
    }

    var attachmentCount: Int {
        if let urls = attachment?.imageUrls, !urls.isEmpty { return urls.count }
        return attachment?.url != nil ? 1 : 0
    }

    var mediaLabel: String {
        switch type {
        case "video": return "동영상"
        case "file": return "파일"
        case "audio": return "음성"
        default: return "사진"
        }
    }

    var mediaTitle: String {
        if let path = localFilePath, !path.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        if let name = attachment?.name, !name.isEmpty {
            return name
        }
        if type == "file", !text.isEmpty {
            return text
        }
        return attachmentCount > 1 ? "\(mediaLabel) \(attachmentCount)장" : mediaLabel
    }

    var senderDisplay: String {
        if is_from_me { return "나" }
        if let s = sender_name, !s.isEmpty { return s }
        if let sid = sender_id, !sid.isEmpty { return String(sid.suffix(6)) }
        return "상대"
    }

    var dateKey: String {
        if let d = DateParsing.parseISO(timestamp) {
            return DateParsing.dayKeyFormatter.string(from: d)
        }
        return String(timestamp.prefix(10))
    }

    var displayDateLabel: String {
        if let d = DateParsing.parseISO(timestamp) {
            return DateParsing.koreanDateFormatter.string(from: d)
        }
        return String(timestamp.prefix(10))
    }

    var displayTime: String {
        if let d = DateParsing.parseISO(timestamp) {
            return DateParsing.timeFormatter.string(from: d)
        }
        return String(timestamp.dropFirst(11).prefix(5))
    }
}

struct MessagePage: Decodable {
    let messages: [Entry]
    let hasMore: Bool
    let total: Int?
    let syncPending: Bool?
    let syncFailed: Bool?
    let historyPending: Bool?
    let deletedMessageIds: [String]?
}

struct Identity: Decodable {
    struct User: Decodable, Equatable {
        let id: String
        let username: String?
        let displayName: String?
        let revision: Int
        let role: String
    }
    let user: User
}

struct SearchHit: Decodable, Identifiable {
    let id: String
    let chatId: String
    let text: String
    let snippet: String
    let isFromMe: Bool
    let senderName: String?
    let timestamp: String
    let type: String
}

struct SearchMemoHit: Decodable, Identifiable {
    var id: String { chatId }
    let chatId: String
    let snippet: String
    let updatedAt: String
}

struct SearchRequestHit: Decodable, Identifiable {
    let id: String
    let chatId: String
    let title: String
    let kind: String
    let status: String
    let createdAt: String
}

struct SearchResponse: Decodable {
    let query: String
    let error: String?
    let messages: [SearchHit]
    let memos: [SearchMemoHit]
    let requests: [SearchRequestHit]
    let truncated: Bool?
}

struct TaskAgendaItem: Decodable, Identifiable {
    let id: String
    let chatId: String
    let chatName: String
    let title: String
    let kind: String?
    let date: String
    let overdue: Bool?
    let assigneeId: String?
    let assigneeName: String
    let stage: String
}

struct TasksResponse: Decodable {
    let today: String
    let tasks: [TaskAgendaItem]
}

struct WorkItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var done: Bool
    var sourceId: String?
}

struct ChatWork: Codable, Equatable {
    var revision = 0
    var assigneeId = ""
    var nextContact = ""
    var deadline = ""
    var waitingFor = ""
    var items: [WorkItem] = []
}

struct WorkPerson: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
}

struct WorkResponse: Decodable {
    let work: ChatWork
    let board: Board?
    let assignees: [WorkPerson]?
}

struct ProjectSuggestion: Decodable, Identifiable {
    var id: String { projectPath }
    let projectPath: String
    let name: String
    let confidence: Double
    let reason: String
    let matchedTerms: [String]
}

struct DownloadedMedia: Decodable {
    let path: String
    let paths: [String]?
    let partial: Bool?
    let count: Int?
    let expectedCount: Int?

    func files(messageID: String) throws -> [URL] {
        if let paths, !paths.isEmpty {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        let url = URL(fileURLWithPath: path)
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            guard url.lastPathComponent == "kakao_" + messageID else { throw CocoaError(.fileReadUnknown) }
            return try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: .skipsHiddenFiles
            )
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        return [url]
    }

    static func copyImages(_ files: [URL], to board: NSPasteboard) throws {
        let items = try files.map { file -> NSPasteboardItem in
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileReadCorruptFile) }
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            item.setString(file.absoluteString, forType: .fileURL)
            return item
        }
        guard !items.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        board.clearContents()
        guard board.writeObjects(items) else { throw CocoaError(.fileWriteUnknown) }
    }
}

enum DateParsing {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "HH:mm"
        return f
    }()

    static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "M/d"
        return f
    }()

    static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let koreanDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "yyyy년 M월 d일 EEEE"
        return f
    }()

    // 같은 시각 문자열을 화면을 그릴 때마다 다시 풀지 않게 결과를 기억한다
    // (방 1,200여 개 행 × 15초마다 갱신에서 ISO 풀기가 멈춤의 큰 몫이었다). 여러 스레드에서 불리므로 잠금
    private static let parseLock = NSLock()
    private static var parsed: [String: Date] = [:]

    static func parseISO(_ value: String) -> Date? {
        parseLock.lock()
        if let hit = parsed[value] { parseLock.unlock(); return hit }
        parseLock.unlock()
        guard let date = isoFractional.date(from: value) ?? isoPlain.date(from: value) else { return nil }
        parseLock.lock()
        if parsed.count > 50_000 { parsed.removeAll(keepingCapacity: true) }
        parsed[value] = date
        parseLock.unlock()
        return date
    }
}
