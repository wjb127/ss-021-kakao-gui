import SwiftUI

// 외부 알림 묶음(크몽·숨고) 가운데 화면: 받은 메시지 목록 + '사이트 열기' + '완료'.
// ★ 이 화면에는 보내기 작성창(DeskComposerBar)·발송 코드를 절대 넣지 않는다.
//   답장은 사람이 사이트 메시지함에서 직접 한다 (카톡 발송 경로 차단).
struct ExternalThreadView: View {
    @ObservedObject var inbox: InboxStore
    let threadId: Int

    @State private var completing = false

    // 목록(15초마다 갱신)에 있으면 그걸, 없으면 상세 응답의 묶음 정보를 쓴다
    private var thread: ExternalThread? {
        if let listed = inbox.externalThreads.first(where: { $0.id == threadId }) { return listed }
        if let detail = inbox.externalDetail, detail.thread.id == threadId { return detail.thread }
        return nil
    }

    private var messages: [ExternalMessage] {
        guard let detail = inbox.externalDetail, detail.thread.id == threadId else { return [] }
        return detail.messages
    }

    // 목록 갱신으로 메시지 수·마지막 시각이 바뀌면 상세를 다시 읽는다
    private var reloadKey: String {
        "\(threadId)|\(thread?.messageCount ?? -1)|\(thread?.lastAt ?? "")"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(CraftTheme.border)
            messageFeed
            Divider().overlay(CraftTheme.border)
            footerNote
        }
        .background(CraftTheme.chatBg)
        .task(id: reloadKey) {
            await inbox.loadExternalDetail(threadId, showSpinner: inbox.externalDetail?.thread.id != threadId)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            if let thread {
                Image(systemName: thread.channelSymbol)
                    .font(.system(size: 22))
                    .foregroundColor(thread.channelColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(thread?.safeTitle ?? "외부 알림")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(CraftTheme.textPrimary)
                        .lineLimit(1)
                    if let thread {
                        Text(thread.channelLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(thread.channelColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(thread.channelColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        if !thread.actionable {
                            Text("공지")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(CraftTheme.badgeAmberText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(CraftTheme.badgeAmberBg, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
                HStack(spacing: 5) {
                    Text("받은 메시지 \(max(thread?.messageCount ?? 0, messages.count))건")
                    if let thread {
                        Text("·")
                        Text("마지막 \(thread.relativeTime)")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundColor(CraftTheme.textSecondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button {
                    if let channel = thread?.channel { inbox.openExternalSite(channel) }
                } label: {
                    Label("사이트 열기", systemImage: "safari")
                }
                .buttonStyle(CraftSecondaryButtonStyle())
                .disabled(thread == nil)
                .help(thread.map { "\($0.channelLabel) 메시지함을 브라우저로 엽니다" } ?? "사이트 열기")

                Button {
                    completing = true
                    Task {
                        await inbox.completeExternal(threadId)
                        completing = false
                    }
                } label: {
                    Label(completing ? "처리 중…" : "완료", systemImage: "checkmark")
                }
                .buttonStyle(CraftPrimaryButtonStyle())
                .disabled(completing)
                .help("이 묶음을 완료 처리하고 목록에서 뺍니다")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(CraftTheme.titlebarBg)
    }

    @ViewBuilder
    private var messageFeed: some View {
        if messages.isEmpty {
            VStack(spacing: 8) {
                if inbox.externalDetailLoading {
                    ProgressView()
                } else {
                    Image(systemName: "tray")
                        .font(.system(size: 24))
                        .foregroundColor(CraftTheme.textMuted)
                    Text("받은 메시지가 없습니다")
                        .font(.system(size: 12.5))
                        .foregroundColor(CraftTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(messages) { message in
                            messageRow(message)
                                .id(message.id)
                        }
                    }
                    .padding(16)
                }
                .onAppear { scrollToLast(proxy) }
                .onChange(of: messages.count) { _ in scrollToLast(proxy) }
            }
        }
    }

    private func messageRow(_ message: ExternalMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message.body.isEmpty ? "(내용 없음)" : message.body)
                .font(.system(size: 13))
                .foregroundColor(CraftTheme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(CraftTheme.bubbleIn, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.bubbleInBorder, lineWidth: 1))
            Text(message.displayDateTime)
                .font(.system(size: 10.5))
                .foregroundColor(CraftTheme.textMuted)
                .padding(.leading, 4)
        }
        .frame(maxWidth: 560, alignment: .leading)
    }

    // 작성창 대신 안내 한 줄 (답장은 사이트에서)
    private var footerNote: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
            Text("알림으로 받은 내용만 보입니다. 답장은 '사이트 열기'로 \(thread?.channelLabel ?? "사이트") 메시지함에서 해 주세요.")
        }
        .font(.system(size: 11.5))
        .foregroundColor(CraftTheme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(CraftTheme.titlebarBg)
    }

    private func scrollToLast(_ proxy: ScrollViewProxy) {
        guard let last = messages.last else { return }
        DispatchQueue.main.async { proxy.scrollTo(last.id, anchor: .bottom) }
    }
}
