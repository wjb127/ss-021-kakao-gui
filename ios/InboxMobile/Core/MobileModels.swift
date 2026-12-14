import Foundation

struct Room: Decodable, Identifiable, Hashable {
    let id: String
    let display_name: String
    let category: String?
    let member_count: Int
    let unread_count: Int
    let last_message_at: String?
    let last_message_preview: String?

    // 15초마다 목록이 갱신돼 안읽음 수가 바뀌어도 NavigationStack 선택이 풀리지 않게 id 로만 비교한다
    static func == (a: Room, b: Room) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var name: String {
        display_name.isEmpty || display_name == "(unknown)" ? "(멤버 \(member_count)명)" : display_name
    }
    var isClient: Bool { category == "client" }
    var canSendKakao: Bool { !id.hasPrefix("manual_") }
}

struct Entry: Decodable, Identifiable, Equatable {
    let id: String
    let sender_id: String?
    let sender_name: String?
    let text: String
    let is_from_me: Bool
    let timestamp: String
    let type: String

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
}

struct MessagePage: Decodable {
    let messages: [Entry]
    let hasMore: Bool
    let total: Int?
}

struct Identity: Decodable {
    struct User: Decodable, Equatable {
        let id: String
        let username: String?
        let displayName: String?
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
    let actionResult: ActionResult?
}

struct ServerError: Decodable {
    let error: String
}
