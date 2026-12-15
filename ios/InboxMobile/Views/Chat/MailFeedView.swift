import SwiftUI
import WebKit

// 메일 방 전용 (데스크 MailFeedView): 말풍선 대신 메일 카드, 원문(HTML) 보기, 답장 입력창.
// 원문은 자바스크립트를 끄고 서버가 붙인 CSP(외부 요청 차단) 그대로 띄운다. 링크는 사파리로 연다

struct MailFeedView: View {
    @EnvironmentObject var store: MobileStore
    let room: Room
    let entries: [Entry]
    let highlightedId: String?
    @Binding var replyTo: String?
    /// 바뀔 때마다 highlightedId 로 다시 스크롤한다 (같은 검색 결과로 다시 이동할 때)
    var jumpNonce: Int = 0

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
                            canReply: store.isAdmin,
                            onOpenHtml: { htmlFor = entry },
                            onReply: { replyTo = entry.id }
                        )
                        .id(entry.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            }
            .background(CraftTheme.chatBg)
            .overlay(alignment: .bottomTrailing) {
                // 말풍선 화면과 같은 '최신 메시지로 이동' 버튼
                if let last = entries.last {
                    Button {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(CraftTheme.textPrimary)
                            .frame(width: 36, height: 36)
                            .background(CraftTheme.surfaceElevated, in: Circle())
                            .overlay(Circle().stroke(CraftTheme.borderStrong, lineWidth: 1))
                            .shadow(color: CraftTheme.cardShadow, radius: 4, y: 2)
                    }
                    .accessibilityLabel("최신 메시지로 이동")
                    .padding(14)
                }
            }
            .onAppear { if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: entries.count) { _, _ in
                if highlightedId == nil, let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onChange(of: jumpNonce) { _, _ in
                if let id = highlightedId { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .task(id: "\(room.id)#\(entries.count)") { await loadItems() }
        .sheet(item: $htmlFor) { entry in
            MailHTMLSheet(
                room: room,
                entry: entry,
                subject: items[entry.id]?.subject ?? MailText.split(entry.text).subject
            )
            .environmentObject(store)
        }
    }

    private func loadItems() async {
        guard let list = await store.mailItems(room: room) else { return }
        items = Dictionary(list.map { ($0.messageId, $0) }, uniquingKeysWith: { a, _ in a })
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
        let parts = MailText.split(entry.text)
        let lines = parts.body.components(separatedBy: "\n")
        // 인용문 앞에 쓴 글이 없으면 접지 않고 그대로 보여 준다
        let qs = MailText.quoteStart(lines).flatMap { i in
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
                    }
                    if let account = item?.account {
                        Text(MailText.accountLabel[account] ?? account)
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
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 9)

            Divider().overlay(CraftTheme.border)

            VStack(alignment: .leading, spacing: 8) {
                Text(main.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AttributedString("(본문 없음)") : Self.linked(main))
                    .font(.system(size: 14))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !quoted.isEmpty {
                    Button(showQuoted ? "이전 메일 접기" : "··· 이전 메일 보기") { showQuoted.toggle() }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    if showQuoted {
                        Text(Self.linked(quoted))
                            .font(.system(size: 12.5))
                            .foregroundColor(CraftTheme.textMuted)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) { Rectangle().fill(CraftTheme.border).frame(width: 2) }
                    }
                }
            }
            .padding(.horizontal, 14)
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
                        .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(entry.is_from_me ? CraftTheme.badgeBlueBg.opacity(0.45) : CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(highlighted ? CraftTheme.mailHighlight : CraftTheme.border, lineWidth: highlighted ? 2 : 1)
        )
        // 데스크는 40, 아이폰은 폭이 좁아 24
        .padding(entry.is_from_me ? .leading : .trailing, 24)
    }

    private var fromLabel: String {
        if entry.is_from_me { return "나" }
        if let item, !item.fromName.isEmpty { return item.fromName }
        return entry.sender_name ?? item?.fromAddr ?? entry.sender_id ?? ""
    }

    private var when: String {
        guard let d = entry.date else { return "" }
        return DateText.mailWhen.string(from: d)
    }

    /// 본문 속 주소를 눌리는 링크로
    static func linked(_ text: String) -> AttributedString {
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

/// 원문(HTML) 보기. 처음엔 외부 이미지까지 막고, '이미지 보기'를 누르면 images=1 로 다시 받는다
private struct MailHTMLSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let room: Room
    let entry: Entry
    let subject: String

    @State private var html: String?
    @State private var failed = ""
    @State private var images = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text(images ? "스크립트 차단" : "스크립트·외부 이미지 차단")
                        .font(.system(size: 11.5))
                        .foregroundColor(CraftTheme.textMuted)
                    Spacer()
                    if !images {
                        Button("이미지 보기") { images = true }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider().overlay(CraftTheme.border)
                Group {
                    if let html {
                        MailHTMLView(html: html)
                    } else if !failed.isEmpty {
                        Text(failed)
                            .foregroundColor(CraftTheme.textMuted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(CraftTheme.windowBg)
            .navigationTitle(subject)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
        }
        .task(id: images) { await load() }
    }

    private func load() async {
        do {
            html = try await store.mailHTML(room: room, messageId: entry.id, images: images)
            failed = ""
        } catch {
            failed = error.localizedDescription
        }
    }
}

/// 자바스크립트 끈 웹 칸. 링크를 누르면 이 칸에서 열지 않고 사파리·메일 앱으로
private struct MailHTMLView: UIViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.loadHTMLString(html, baseURL: nil)
        context.coordinator.loaded = html
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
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
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

/// 메일 방 답장 입력창 (데스크 MailComposerBar). 보내는 계정·받는 사람·제목은 서버가 정한다. 발송은 확인창을 거친 뒤에만
struct MailComposerBar: View {
    @EnvironmentObject var store: MobileStore
    let room: Room
    @Binding var replyTo: String?

    @State private var preview: MailPreview?
    /// 지금 preview 가 어느 방·답장 대상의 것인지. 대상이 바뀌면 다시 받기 전에 비운다
    @State private var previewKey: String?
    @State private var previewError = ""
    @State private var draft = ""
    /// 보내기를 누른 순간의 글과 답장 대상. 확인창 문구와 실제 발송은 이것만 쓴다
    /// (확인창이 떠 있는 동안 5초 갱신으로 미리보기가 바뀌어도 확인한 메일에만 답장한다)
    @State private var pendingText = ""
    @State private var pendingPreview: MailPreview?
    @State private var confirming = false
    @State private var sendError = ""
    @State private var sendWarning = ""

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
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            if !sendError.isEmpty {
                Text(sendError)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.badgeRed)
                    .textSelection(.enabled)
            }
            if !sendWarning.isEmpty {
                Text(sendWarning)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.badgeAmberText)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("메일 답장 입력…", text: $draft, axis: .vertical)
                    .font(.system(size: 15))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(2...6)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.borderStrong, lineWidth: 1))
                    .disabled(store.sending || preview == nil)
                Button(store.sending ? "보내는 중" : "보내기") {
                    pendingText = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    pendingPreview = preview
                    confirming = true
                }
                .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                .disabled(store.sending || preview == nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(CraftTheme.chatBg)
        .overlay(alignment: .top) { Rectangle().fill(CraftTheme.border).frame(height: 1) }
        .task(id: "\(room.id)#\(replyTo ?? "")#\(store.entries.count)") { await loadPreview() }
        .alert("이 메일을 보낼까요?", isPresented: $confirming) {
            Button("취소", role: .cancel) {}
            Button("보내기") { send() }
        } message: {
            if let target = pendingPreview {
                Text("보내는 계정: \(target.accountLabel) (\(target.from))\n받는 사람: \(target.to)\n제목: \(target.subject)\n\n\(ChatView.preview(pendingText))")
            }
        }
    }

    private func loadPreview() async {
        let key = "\(room.id)#\(replyTo ?? "")"
        // 답장 대상이 바뀌면 이전 대상의 미리보기로 보내지 않게 먼저 비운다 (새 메시지로 다시 받을 때는 그대로 둔다)
        if previewKey != key {
            preview = nil
            previewKey = key
        }
        do {
            let next = try await store.mailPreview(room: room, replyTo: replyTo)
            // 그사이 대상이 또 바뀌었으면 늦게 온 응답은 버린다
            guard !Task.isCancelled else { return }
            preview = next
            previewError = ""
        } catch {
            guard !Task.isCancelled else { return }
            preview = nil
            previewError = error.localizedDescription
        }
    }

    /// 확인창의 "보내기" 에서만 호출된다. 확인창에 보인 답장 대상(pendingPreview)으로 보낸다
    private func send() {
        guard let target = pendingPreview, !pendingText.isEmpty else { return }
        let text = pendingText
        let original = draft
        sendError = ""
        sendWarning = ""
        Task {
            switch await store.sendMail(room: room, text: text, replyToMessageId: target.messageId) {
            case .sent:
                // 발송 중에 새로 쓴 글은 지우지 않는다
                if draft == original { draft = "" }
                replyTo = nil
                store.showToast("메일을 보냈습니다")
            case .failed(let message):
                sendError = message
            case .unknown:
                sendWarning = "보냈는지 확인하지 못했어요. 대화에 보이면 글을 지우고, 안 보이면 다시 보내 주세요."
            }
        }
    }
}
