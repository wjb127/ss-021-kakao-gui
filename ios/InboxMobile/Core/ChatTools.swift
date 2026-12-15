import Foundation

// 대화창 도구(첨부 받기·복사·검색·이동·메일)의 응답 모델과 경로·문구 조립. 데스크 ChatPaneView·MailFeedView 와 같은 API·형식

/// POST /api/download-attachment 응답 (데스크 DownloadedMedia). path 는 맥의 로컬 경로라 아이폰은 받음 표시에만 쓴다
struct DownloadedMedia: Decodable, Equatable {
    let path: String?
    let paths: [String]?
    let partial: Bool?
    let count: Int?
    let expectedCount: Int?
}

/// 대화 내 검색 결과 한 건 (데스크 SearchHit)
struct SearchHit: Decodable, Identifiable, Equatable {
    let id: String
    let chatId: String
    let text: String
    let snippet: String
    let isFromMe: Bool
    let senderName: String?
    let timestamp: String
    let type: String
}

/// GET /api/search 응답. 대화 내 검색은 messages 만 쓴다 (memos·requests 는 통합 검색 묶음에서)
struct ChatSearchResponse: Decodable {
    let error: String?
    let messages: [SearchHit]
}

/// GET /api/messages/export 응답
struct ExportResponse: Decodable {
    let messages: [Entry]
    let sourceLine: String
    let since: String?
}

/// 메일 방 카드 정보 (데스크 MailItem)
struct MailItem: Decodable, Equatable {
    let messageId: String
    let account: String
    let subject: String
    let fromAddr: String
    let fromName: String
    let replyTo: String
    let hasHtml: Bool
    let htmlTruncated: Bool
}

struct MailListResponse: Decodable {
    let items: [MailItem]
}

/// 메일 답장 미리보기 (데스크 MailComposerBar.Preview)
struct MailPreview: Decodable, Equatable {
    let messageId: String
    let accountLabel: String
    let from: String
    let to: String
    let subject: String
}

enum ChatPaths {
    /// URLComponents 는 '+' 를 그대로 두므로 직접 바꾼다 (서버에서 공백으로 풀리지 않게)
    static func query(_ items: [URLQueryItem]) -> String {
        var parts = URLComponents()
        parts.queryItems = items
        return (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    static let downloadPath = "/api/download-attachment"

    static func downloadBody(chatId: String, messageId: String, force: Bool = false) -> [String: Any] {
        var body: [String: Any] = ["chatId": chatId, "messageId": messageId]
        if force { body["force"] = true }
        return body
    }

    /// 서버에 받아 둔 첨부의 바이트. 여러 장은 폴더 안 파일 이름순 index
    static func attachment(chatId: String, messageId: String, index: Int) -> String {
        "/api/attachments?" + query([
            URLQueryItem(name: "chatId", value: chatId),
            URLQueryItem(name: "messageId", value: messageId),
            URLQueryItem(name: "index", value: String(index)),
        ])
    }

    /// N일 복사(recent)·전체 복사(all)
    static func export(chatId: String, all: Bool, days: Int) -> String {
        "/api/messages/export?" + query([
            URLQueryItem(name: "chatId", value: chatId),
            URLQueryItem(name: "scope", value: all ? "all" : "recent"),
            URLQueryItem(name: "days", value: String(days)),
        ])
    }

    static func search(query q: String, chatId: String) -> String {
        "/api/search?" + query([
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "chatId", value: chatId),
        ])
    }

    /// 특정 메시지 앞뒤 60개 (인용·검색 결과로 이동할 때)
    static func around(chatId: String, messageId: String) -> String {
        "/api/messages?" + query([
            URLQueryItem(name: "chatId", value: chatId),
            URLQueryItem(name: "aroundMessageId", value: messageId),
            URLQueryItem(name: "radius", value: "60"),
            URLQueryItem(name: "sync", value: "0"),
        ])
    }

    static let mailPath = "/api/mail"

    static func mailList(chatId: String) -> String {
        mailPath + "?" + query([URLQueryItem(name: "chatId", value: chatId)])
    }

    static func mailHTML(chatId: String, messageId: String, images: Bool) -> String {
        var items = [URLQueryItem(name: "chatId", value: chatId), URLQueryItem(name: "id", value: messageId)]
        if images { items.append(URLQueryItem(name: "images", value: "1")) }
        return mailPath + "?" + query(items)
    }

    static func mailPreview(chatId: String, replyTo: String?) -> String {
        var items = [URLQueryItem(name: "chatId", value: chatId), URLQueryItem(name: "preview", value: "1")]
        if let replyTo { items.append(URLQueryItem(name: "replyTo", value: replyTo)) }
        return mailPath + "?" + query(items)
    }

    /// 메일 답장 발송 본문. 확인창의 "보내기" 에서만 쓴다 (서버가 confirmed 와 send_enabled 를 확인)
    static func mailReplyBody(chatId: String, text: String, replyToMessageId: String) -> [String: Any] {
        ["chatId": chatId, "action": "reply", "text": text, "replyToMessageId": replyToMessageId, "confirmed": true]
    }
}

enum ChatText {
    /// 텍스트 모드 평문 (데스크 PlainTextFeedView.formattedText 와 같은 형식)
    static func plain(chatId: String, entries: [Entry]) -> String {
        if entries.isEmpty { return "표시할 메시지가 없습니다." }
        let lines = entries.map { entry -> String in
            let ts = entry.timestamp.prefix(16).replacingOccurrences(of: "T", with: " ")
            let sender = entry.is_from_me ? "나" : (entry.sender_name ?? "상대")
            let deleted = entry.is_deleted == true ? " (삭제됨, 원문 보존)" : ""
            let edited = entry.is_edited == true ? " (수정됨)" : ""
            // 데스크 mediaLabel(기본 "사진")은 모바일 attachmentLabel 이다
            let body = entry.text.isEmpty ? "[\(entry.attachmentLabel)]" : entry.text
            let mediaNote: String
            if let path = entry.localFilePath, !path.isEmpty {
                mediaNote = " [다운로드됨: \(path)]"
            } else if entry.hasMedia {
                mediaNote = " [미다운로드: \(entry.mediaTitle)]"
            } else {
                mediaNote = ""
            }
            return "[\(ts)] \(sender)\(deleted)\(edited): \(body)\(mediaNote)"
        }
        return lines.joined(separator: "\n\n") + "\n\n# chat_id: \(chatId) · \(entries.count)건"
    }

    /// 복사할 글과 건수 (데스크 copyMessages). 화면에 있는 메시지와 서버 결과를 합쳐 since 이후만. 없으면 nil
    static func export(loaded: [Entry], result: ExportResponse) -> (text: String, count: Int)? {
        var merged: [String: Entry] = [:]
        for e in loaded + result.messages { merged[e.id] = e }
        let filtered = merged.values
            .filter { entry in result.since.map { entry.timestamp >= $0 } ?? true }
            .sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
        guard !filtered.isEmpty else { return nil }
        let lines = filtered.map { entry -> String in
            let sender = entry.is_from_me ? "나" : (entry.sender_name ?? "상대")
            let deleted = entry.is_deleted == true ? " (삭제됨, 원문 보존)" : ""
            let body = entry.text.isEmpty ? "[\(entry.type)]" : entry.text
            let localNote = entry.localFilePath.map { " [다운로드됨: \($0)]" } ?? ""
            return "[\(entry.timestamp)] \(sender)\(deleted): \(body)\(localNote)"
        }
        return (lines.joined(separator: "\n") + "\n\n" + result.sourceLine, filtered.count)
    }
}

// MARK: - 메일 글 나누기 (데스크 MailFeedView 와 같은 규칙)

enum MailText {
    /// "[제목]\n\n본문" → 제목·본문
    static func split(_ text: String) -> (subject: String, body: String) {
        guard text.hasPrefix("["), let close = text.firstIndex(of: "]") else { return ("", text) }
        let subject = String(text[text.index(after: text.startIndex)..<close])
        if subject.contains("\n") { return ("", text) }
        var rest = String(text[text.index(after: close)...])
        while rest.hasPrefix("\n") { rest.removeFirst() }
        return (subject, rest)
    }

    /// 인용된 지난 메일이 시작하는 줄
    static func quoteStart(_ lines: [String]) -> Int? {
        guard lines.count > 1 else { return nil }
        for i in 1..<lines.count {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            if l.hasPrefix(">") { return i }
            if l.range(of: #"^(On .+wrote:|.+작성:|-----\s*Original Message\s*-----|-+\s*원본 메일\s*-+)$"#, options: [.regularExpression, .caseInsensitive]) != nil { return i }
        }
        return nil
    }

    static let accountLabel = ["gmail": "지메일", "naver": "네이버"]
}

extension Entry {
    /// 문자 방 첨부: 수집기 사본이 있어 바로 보이고, '다운로드'로 다운로드 폴더에 복사한다 (데스크 isSmsAttachment)
    var isSmsAttachment: Bool {
        (chat_id ?? "").hasPrefix("manual_sms_") && !(localFilePath ?? "").isEmpty
    }

    /// 다운로드 폴더로 아직 안 옮긴 문자 첨부 (데스크 smsNeedsDownload)
    var smsNeedsDownload: Bool {
        isSmsAttachment && (localFilePath ?? "").contains("/.kakaocli/sms-attachments/")
    }

    var isDownloaded: Bool { !(localFilePath ?? "").isEmpty }
}
