import Foundation

// 색은 hex 값만 둔다. SwiftUI Color 는 CraftTheme 에서 만든다 (색 정의는 테마 한 곳)

/// 진행 단계 (데스크 Models.swift Stage 와 같은 값·이름·기본 색)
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
}

/// 연락이 들어온 채널 (데스크 RoomListView.swift MessageChannel 과 같은 판정·글자)
enum MessageChannel: String, CaseIterable {
    case all, kakao, sms, telegram, mail, kmong, external

    var title: String {
        switch self {
        case .all: return "모든 채널"
        case .kakao: return "카카오톡"
        case .sms: return "문자"
        case .telegram: return "텔레그램"
        case .mail: return "메일"
        case .kmong: return "크몽"
        case .external: return "외부"
        }
    }

    var letter: String {
        switch self {
        case .all: return "全"
        case .kakao: return "K"
        case .sms: return "S"
        case .telegram: return "T"
        case .mail: return "@"
        case .kmong: return "M"
        case .external: return "外"
        }
    }

    /// 아직 수집을 안 붙인 채널은 메뉴에서 고를 수 없다
    var connected: Bool { true }
}

struct Board: Decodable, Equatable {
    let stage: String
    let revision: Int
    let position: Double?
}

struct Room: Decodable, Identifiable, Hashable {
    let id: String
    let display_name: String
    let category: String?
    let member_count: Int
    let unread_count: Int
    let last_message_at: String?
    let last_message_preview: String?
    /// 진행 단계. 없거나 모양이 달라도 방 목록 전체가 실패하지 않게 따로 관대하게 읽는다
    var board: Board? = nil

    private enum CodingKeys: String, CodingKey {
        case id, display_name, category, member_count, unread_count, last_message_at, last_message_preview, board
    }

    // 15초마다 목록이 갱신돼 안읽음 수가 바뀌어도 NavigationStack 선택이 풀리지 않게 id 로만 비교한다
    static func == (a: Room, b: Room) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var name: String {
        display_name.isEmpty || display_name == "(unknown)" ? "(멤버 \(member_count)명)" : display_name
    }
    var isClient: Bool { category == "client" }
    var canSendKakao: Bool { !id.hasPrefix("manual_") }

    /// 문자 방 · 메일 방 · 붙여넣은 수동 대화(외부) · 그 밖은 카카오톡
    var channel: MessageChannel {
        if id.hasPrefix("manual_sms_") { return .sms }
        if id.hasPrefix("manual_mail_") { return .mail }
        if id.hasPrefix("manual_tg_") { return .telegram }
        if id.hasPrefix("manual_kmong_") { return .kmong }
        if id.hasPrefix("manual_") { return .external }
        return .kakao
    }

    var stageEnum: Stage { Stage(rawValue: board?.stage ?? "new") ?? .new }

    var categoryLabel: String? {
        switch category {
        case "client": return "고객"
        case "casual": return "잡담"
        case "bot": return "봇"
        default: return nil
        }
    }

    /// 방 아이콘: 문자·메일·수동 대화·단톡·1:1 (데스크 roomAvatar 와 같은 기호)
    var avatarSymbol: String {
        if id.hasPrefix("manual_sms_") { return "message.fill" }
        if id.hasPrefix("manual_mail_") { return "envelope.fill" }
        if id.hasPrefix("manual_tg_") { return "paperplane.fill" }
        if id.hasPrefix("manual_") { return "bubble.left.fill" }
        return member_count > 2 ? "person.2.fill" : "person.fill"
    }
}

extension Room {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        display_name = try c.decode(String.self, forKey: .display_name)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        member_count = try c.decode(Int.self, forKey: .member_count)
        unread_count = try c.decode(Int.self, forKey: .unread_count)
        last_message_at = try c.decodeIfPresent(String.self, forKey: .last_message_at)
        last_message_preview = try c.decodeIfPresent(String.self, forKey: .last_message_preview)
        board = try? c.decodeIfPresent(Board.self, forKey: .board)
    }
}

struct Entry: Decodable, Identifiable, Equatable {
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

    let id: String
    let sender_id: String?
    let sender_name: String?
    let text: String
    let is_from_me: Bool
    let timestamp: String
    let type: String
    // 아래는 데스크 Entry 와 맞춘 선택 필드. 하나가 어긋나도 메시지 페이지 전체가 실패하지 않게 관대하게 읽는다
    var chat_id: String? = nil
    var reply: Quote? = nil
    var attachment: Attachment? = nil
    var is_edited: Bool? = nil
    var is_deleted: Bool? = nil
    var localFilePath: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, sender_id, sender_name, text, is_from_me, timestamp, type
        case chat_id, reply, attachment, is_edited, is_deleted, localFilePath
    }

    var mediaLabel: String {
        switch type {
        case "photo", "image", "multi_photo": return "사진"
        case "video": return "동영상"
        case "file": return "파일"
        case "audio": return "음성"
        default: return "메시지"
        }
    }
    var bodyText: String { text.isEmpty ? "[\(mediaLabel)]" : MessageText.normalized(text) }
    var senderDisplay: String {
        if is_from_me { return "나" }
        if let s = sender_name, !s.isEmpty { return s }
        if let s = sender_id, !s.isEmpty { return String(s.suffix(6)) }
        return "상대"
    }
    var date: Date? { DateText.parse(timestamp) }

    // MARK: 첨부 (데스크 Models.swift Entry 계산 속성과 같은 판정)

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

    var hasDownloadUrl: Bool {
        if (chat_id ?? "").hasPrefix("manual_sms_") && !(localFilePath ?? "").isEmpty { return true }
        if let url = attachment?.url, !url.isEmpty { return true }
        if let urls = attachment?.imageUrls, !urls.isEmpty { return true }
        return false
    }

    var attachmentCount: Int {
        if let urls = attachment?.imageUrls, !urls.isEmpty { return urls.count }
        return attachment?.url != nil ? 1 : 0
    }

    /// 첨부 종류 이름. 데스크처럼 기타 종류는 사진으로 본다 (글 말풍선의 [메시지] 와는 별개)
    var attachmentLabel: String {
        switch type {
        case "video": return "동영상"
        case "file": return "파일"
        case "audio": return "음성"
        default: return "사진"
        }
    }

    var mediaTitle: String {
        if let path = localFilePath, !path.isEmpty { return URL(fileURLWithPath: path).lastPathComponent }
        if let name = attachment?.name, !name.isEmpty { return name }
        if type == "file", !text.isEmpty { return text }
        return attachmentCount > 1 ? "\(attachmentLabel) \(attachmentCount)장" : attachmentLabel
    }

    /// 첨부 말풍선의 "사진" 같은 자리표시 글자는 첨부 카드와 겹치므로 본문에서 뺀다 (데스크 isPlaceholderText)
    var isPlaceholderText: Bool {
        hasMedia && (text == attachmentLabel || text == mediaTitle || text == "사진"
            || (text.hasPrefix("사진 ") && text.hasSuffix("장")))
    }

    /// 말풍선 본문. 첨부만 있는 메시지는 빈 글 (첨부 카드가 대신 보인다)
    var bubbleText: String {
        if text.isEmpty { return hasMedia ? "" : "[\(mediaLabel)]" }
        return isPlaceholderText ? "" : MessageText.normalized(text)
    }

    var dateKey: String {
        if let d = date { return DateText.dayKey.string(from: d) }
        return String(timestamp.prefix(10))
    }
}

extension Entry {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sender_id = try c.decodeIfPresent(String.self, forKey: .sender_id)
        sender_name = try c.decodeIfPresent(String.self, forKey: .sender_name)
        text = try c.decode(String.self, forKey: .text)
        is_from_me = try c.decode(Bool.self, forKey: .is_from_me)
        timestamp = try c.decode(String.self, forKey: .timestamp)
        type = try c.decode(String.self, forKey: .type)
        chat_id = try? c.decodeIfPresent(String.self, forKey: .chat_id)
        reply = try? c.decodeIfPresent(Quote.self, forKey: .reply)
        attachment = try? c.decodeIfPresent(Attachment.self, forKey: .attachment)
        is_edited = try? c.decodeIfPresent(Bool.self, forKey: .is_edited)
        is_deleted = try? c.decodeIfPresent(Bool.self, forKey: .is_deleted)
        localFilePath = try? c.decodeIfPresent(String.self, forKey: .localFilePath)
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
        /// 데스크는 이 값이 바뀌면 캐시를 비운다. 옛 서버 응답에 없을 수 있어 선택값
        var revision: Int? = nil
        let role: String
    }
    let user: User
}

struct AutoState: Decodable, Equatable {
    struct ActionResult: Decodable, Equatable {
        let ok: Bool
        let message: String
    }
    let enabled: Bool
    let deploy: Bool
    let replyOnly: Bool?
    let master: Bool
    let projectPaths: [String]
    /// 대기열·세션·최근 기록. 모양이 어긋나도 토글 상태는 읽히게 따로 관대하게 읽는다
    var status: AutoStatus? = nil
    let actionResult: ActionResult?

    private enum CodingKeys: String, CodingKey {
        case enabled, deploy, replyOnly, master, projectPaths, status, actionResult
    }
}

extension AutoState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        deploy = try c.decode(Bool.self, forKey: .deploy)
        replyOnly = try c.decodeIfPresent(Bool.self, forKey: .replyOnly)
        master = try c.decode(Bool.self, forKey: .master)
        projectPaths = try c.decode([String].self, forKey: .projectPaths)
        status = try? c.decodeIfPresent(AutoStatus.self, forKey: .status)
        actionResult = try c.decodeIfPresent(ActionResult.self, forKey: .actionResult)
    }
}

struct ServerError: Decodable {
    let error: String
}
