import SwiftUI
import AppKit
import WebKit

// 메일 방 전용: 말풍선 대신 메일 카드, 원문(HTML) 보기, 답장 입력창
// 원문은 자바스크립트를 끄고 서버가 붙인 CSP(외부 요청 차단) 그대로 띄운다. 링크는 기본 브라우저로 연다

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

private let mailAccountLabel = ["gmail": "지메일", "naver": "네이버"]

/** "[제목]\n\n본문" → 제목·본문 */
func splitMailText(_ text: String) -> (subject: String, body: String) {
    guard text.hasPrefix("["), let close = text.firstIndex(of: "]") else { return ("", text) }
    let subject = String(text[text.index(after: text.startIndex)..<close])
    if subject.contains("\n") { return ("", text) }
    var rest = String(text[text.index(after: close)...])
    while rest.hasPrefix("\n") { rest.removeFirst() }
    return (subject, rest)
}

/** 인용된 지난 메일이 시작하는 줄 */
private func quoteStart(_ lines: [String]) -> Int? {
    guard lines.count > 1 else { return nil }
    for i in 1..<lines.count {
        let l = lines[i].trimmingCharacters(in: .whitespaces)
        if l.hasPrefix(">") { return i }
        if l.range(of: #"^(On .+wrote:|.+작성:|-----\s*Original Message\s*-----|-+\s*원본 메일\s*-+)$"#, options: [.regularExpression, .caseInsensitive]) != nil { return i }
    }
    return nil
}

struct MailFeedView: View {
    @ObservedObject var inbox: InboxStore
    let room: Room
    let entries: [Entry]
    let highlightedId: String?
    @Binding var replyTo: String?

    @State private var items: [String: MailItem] = [:]
    @State private var htmlFor: Entry?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(entries) { entry in
                        MailCardView(
                            entry: entry,
                            item: items[entry.id],
                            highlighted: highlightedId == entry.id,
                            canReply: inbox.admin,
                            onOpenHtml: { htmlFor = entry },
                            onReply: { replyTo = entry.id }
                        )
                        .id(entry.id)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .background(CraftTheme.chatBg)
            .overlay(alignment: .bottomTrailing) {
                // 말풍선 화면과 같은 '최신 메시지로 이동' 버튼
                if let last = entries.last {
                    ScrollToBottomButton {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            .onAppear { if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: entries.count) { _ in
                if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onChange(of: highlightedId) { id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .task(id: "\(room.id)#\(entries.count)") { await loadItems() }
        .sheet(item: $htmlFor) { entry in
            MailHTMLSheet(inbox: inbox, roomId: room.id, entry: entry, subject: items[entry.id]?.subject ?? splitMailText(entry.text).subject)
        }
    }

    private func loadItems() async {
        struct Resp: Decodable { let items: [MailItem] }
        let path = "/api/mail?chatId=\(room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id)"
        guard let data = try? await inbox.request(path),
              let resp = try? JSONDecoder().decode(Resp.self, from: data) else { return }
        items = Dictionary(resp.items.map { ($0.messageId, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

private struct MailCardView: View {
    let entry: Entry
    let item: MailItem?
    let highlighted: Bool
    let canReply: Bool
    let onOpenHtml: () -> Void
    let onReply: () -> Void

    @State private var showQuoted = false

    var body: some View {
        let parts = splitMailText(entry.text)
        let lines = parts.body.components(separatedBy: "\n")
        // 인용문 앞에 쓴 글이 없으면 접지 않고 그대로 보여 준다
        let qs = quoteStart(lines).flatMap { i in
            lines[..<i].joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : i
        }
        let main = qs.map { lines[..<$0].joined(separator: "\n") } ?? parts.body
        let quoted = qs.map { lines[$0...].joined(separator: "\n") } ?? ""

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(parts.subject.isEmpty ? (item?.subject ?? "(제목 없음)") : parts.subject)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    ChannelBadge(channel: .mail, size: 14)
                    Text(fromLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    if !entry.is_from_me, let item, !item.fromName.isEmpty {
                        Text("<\(item.fromAddr)>")
                            .font(.system(size: 11))
                            .foregroundColor(CraftTheme.textMuted)
                            .textSelection(.enabled)
                    }
                    if let account = item?.account {
                        Text(mailAccountLabel[account] ?? account)
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.textSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(CraftTheme.border.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(when)
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 9)

            Divider().overlay(CraftTheme.border)

            VStack(alignment: .leading, spacing: 8) {
                Text(main.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(본문 없음)" : linked(main))
                    .font(.system(size: 13))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !quoted.isEmpty {
                    Button(showQuoted ? "이전 메일 접기" : "··· 이전 메일 보기") { showQuoted.toggle() }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    if showQuoted {
                        Text(linked(quoted))
                            .font(.system(size: 12))
                            .foregroundColor(CraftTheme.textMuted)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) { Rectangle().fill(CraftTheme.border).frame(width: 2) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().overlay(CraftTheme.border)

            HStack(spacing: 8) {
                if item?.hasHtml == true {
                    Button("원문 보기", action: onOpenHtml)
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                }
                if item?.htmlTruncated == true {
                    Text("원문이 너무 커서 저장하지 않음")
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                }
                Spacer()
                if canReply && !entry.is_from_me {
                    Button("답장", action: onReply)
                        .buttonStyle(CraftPrimaryButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(entry.is_from_me ? CraftTheme.badgeBlueBg.opacity(0.45) : CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(highlighted ? Color(hex: 0xF2C94C) : CraftTheme.border, lineWidth: highlighted ? 2 : 1)
        )
        .padding(entry.is_from_me ? .leading : .trailing, 40)
    }

    private var fromLabel: String {
        if entry.is_from_me { return "나" }
        if let item, !item.fromName.isEmpty { return item.fromName }
        return entry.sender_name ?? item?.fromAddr ?? entry.sender_id ?? ""
    }

    private var when: String {
        let f = ISO8601DateFormatter()
        guard let d = f.date(from: entry.timestamp) else { return "" }
        let out = DateFormatter()
        out.locale = Locale(identifier: "ko_KR")
        out.dateFormat = "M월 d일 HH:mm"
        return out.string(from: d)
    }

    /** 본문 속 주소를 눌리는 링크로 */
    private func linked(_ text: String) -> AttributedString {
        var attr = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return attr }
        let ns = text as NSString
        for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let url = match.url, let r = Range(match.range, in: text),
                  let lower = AttributedString.Index(r.lowerBound, within: attr),
                  let upper = AttributedString.Index(r.upperBound, within: attr) else { continue }
            attr[lower..<upper].link = url
            attr[lower..<upper].underlineStyle = .single
        }
        return attr
    }
}

private struct MailHTMLSheet: View {
    @ObservedObject var inbox: InboxStore
    let roomId: String
    let entry: Entry
    let subject: String
    @Environment(\.dismiss) private var dismiss
    @State private var html: String?
    @State private var failed = ""
    @State private var images = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(subject)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(images ? "스크립트 차단" : "스크립트·외부 이미지 차단")
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.textMuted)
                Spacer()
                if !images {
                    Button("이미지 보기") { images = true }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                }
                Button("닫기") { dismiss() }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            Group {
                if let html {
                    MailHTMLView(html: html)
                } else if !failed.isEmpty {
                    Text(failed).foregroundColor(CraftTheme.textMuted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 760, idealWidth: 860, minHeight: 620, idealHeight: 760)
        .task(id: images) { await load() }
    }

    private func load() async {
        let q = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        let path = "/api/mail?chatId=\(q(roomId))&id=\(q(entry.id))\(images ? "&images=1" : "")"
        do {
            let data = try await inbox.request(path, timeout: 30)
            html = String(decoding: data, as: UTF8.self)
        } catch {
            failed = error.localizedDescription
        }
    }
}

/** 자바스크립트 끈 웹 칸. 링크를 누르면 이 칸에서 열지 않고 기본 브라우저로 */
private struct MailHTMLView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.loadHTMLString(html, baseURL: nil)
        context.coordinator.loaded = html
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.loaded != html {
            context.coordinator.loaded = html
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .other, action.targetFrame?.isMainFrame != false, action.request.url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            if let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

/** 메일 방 답장 입력창. 보내는 계정·받는 사람·제목은 서버가 정한다 */
struct MailComposerBar: View {
    @ObservedObject var inbox: InboxStore
    let room: Room
    @Binding var replyTo: String?

    struct Preview: Decodable, Equatable {
        let messageId: String
        let accountLabel: String
        let from: String
        let to: String
        let subject: String
    }

    @State private var preview: Preview?
    @State private var previewError = ""
    @State private var draft = ""
    @State private var confirming = false
    @State private var busy = false
    @State private var sendError = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ChannelBadge(channel: .mail, size: 15)
                if let preview {
                    Text(preview.subject)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Text("\(preview.from) → \(preview.to)")
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                } else {
                    Text(previewError.isEmpty ? "답장 대상 확인 중…" : previewError)
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                }
                Spacer()
            }
            .lineLimit(1)
            if !sendError.isEmpty {
                Text(sendError)
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.badgeRed)
                    .textSelection(.enabled)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextEditor(text: $draft)
                    .font(.system(size: 13))
                    .frame(minHeight: 56, maxHeight: 140)
                    .padding(4)
                    .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.borderStrong, lineWidth: 1))
                    .disabled(busy || preview == nil)
                Button("보내기 ⌘↵") { confirming = true }
                    .buttonStyle(CraftPrimaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(busy || preview == nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(CraftTheme.chatBg)
        .overlay(alignment: .top) { Rectangle().fill(CraftTheme.border).frame(height: 1) }
        .task(id: "\(room.id)#\(replyTo ?? "")#\(inbox.entries.count)") { await loadPreview() }
        .alert("이 메일을 보낼까요?", isPresented: $confirming) {
            Button("취소", role: .cancel) {}
            Button("보내기") { Task { await send() } }
        } message: {
            if let preview {
                Text("보내는 계정: \(preview.accountLabel) (\(preview.from))\n받는 사람: \(preview.to)\n제목: \(preview.subject)\n\n\(draft)")
            }
        }
    }

    private func loadPreview() async {
        let q = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        var path = "/api/mail?chatId=\(q(room.id))&preview=1"
        if let replyTo { path += "&replyTo=\(q(replyTo))" }
        do {
            let data = try await inbox.request(path)
            preview = try JSONDecoder().decode(Preview.self, from: data)
            previewError = ""
        } catch {
            preview = nil
            previewError = error.localizedDescription
        }
    }

    private func send() async {
        guard let preview else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sendError = ""
        busy = true
        defer { busy = false }
        do {
            _ = try await inbox.request(
                "/api/mail",
                body: ["chatId": room.id, "action": "reply", "text": text, "replyToMessageId": preview.messageId, "confirmed": true],
                timeout: 60
            )
            draft = ""
            replyTo = nil
            await inbox.read(room.id)
            inbox.showToast("메일을 보냈습니다")
        } catch {
            sendError = error.localizedDescription
        }
    }
}
