import SwiftUI

/// 외부 알림 묶음(크몽·숨고) 상세 (데스크 ExternalThreadView): 받은 메시지 목록 + '사이트 열기' + '완료'.
/// ★ 이 화면에는 보내기 작성창·발송 코드를 절대 넣지 않는다. 답장은 사람이 사이트 메시지함에서 직접 한다
struct ExternalThreadView: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.openURL) private var openURL
    let threadId: Int

    @State private var completing = false
    @State private var mergeOpen = false
    @State private var renameOpen = false
    @State private var renameText = ""

    // 목록(15초마다 갱신)에 있으면 그걸, 없으면 상세 응답의 묶음 정보를 쓴다
    private var thread: ExternalThread? {
        if let listed = store.externalThreads.first(where: { $0.id == threadId }) { return listed }
        if let detail = store.externalDetail, detail.thread.id == threadId { return detail.thread }
        return nil
    }

    private var messages: [ExternalMessage] {
        guard let detail = store.externalDetail, detail.thread.id == threadId else { return [] }
        return detail.messages
    }

    // 목록 갱신으로 메시지 수·마지막 시각이 바뀌면 상세를 다시 읽는다
    private var reloadKey: String {
        "\(threadId)|\(thread?.messageCount ?? -1)|\(thread?.lastAt ?? "")"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(CraftTheme.border).frame(height: 1)
            messageFeed
            Rectangle().fill(CraftTheme.border).frame(height: 1)
            footerNote
        }
        .background(CraftTheme.chatBg)
        .navigationTitle(thread?.safeTitle ?? "외부 알림")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        mergeOpen = true
                    } label: {
                        Label("다른 묶음 합쳐 넣기…", systemImage: "arrow.triangle.merge")
                    }
                    .disabled(thread == nil)
                    Button {
                        renameText = thread?.title ?? ""
                        renameOpen = true
                    } label: {
                        Label("제목 바꾸기…", systemImage: "pencil")
                    }
                    .disabled(thread == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("묶음 메뉴")
            }
        }
        .task(id: reloadKey) {
            await store.loadExternalDetail(threadId, showSpinner: store.externalDetail?.thread.id != threadId)
        }
        .sheet(isPresented: $mergeOpen) {
            if let thread {
                ExternalMergeSheet(target: thread).environmentObject(store)
            }
        }
        .alert("묶음 제목 바꾸기", isPresented: $renameOpen) {
            TextField("고객 이름 등", text: $renameText)
            Button("취소", role: .cancel) {}
            Button("저장") {
                let title = renameText
                Task { await store.renameExternal(threadId, title: title) }
            }
        } message: {
            Text("크몽 알림에는 보낸 사람이 없어 제목을 직접 달아 구분합니다.")
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let thread {
                    let color = CraftTheme.externalChannelColor(thread.channel)
                    Image(systemName: thread.channelSymbol)
                        .font(.system(size: 22))
                        .foregroundColor(color)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(thread?.safeTitle ?? "외부 알림")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(CraftTheme.textPrimary)
                            .lineLimit(1)
                        if let thread {
                            ExternalChannelTag(thread: thread, size: 10)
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
                            Text("마지막 \(DateText.relative(thread.lastAt))")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textSecondary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button {
                    if let url = thread?.siteURL { openURL(url) }
                } label: {
                    Label("사이트 열기", systemImage: "safari")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CraftSecondaryButtonStyle())
                .disabled(thread?.siteURL == nil)
                .accessibilityHint(thread.map { "\($0.channelLabel) 메시지함을 브라우저로 엽니다" } ?? "")

                Button {
                    completing = true
                    Task {
                        await store.completeExternal(threadId)
                        completing = false
                    }
                } label: {
                    Label(completing ? "처리 중…" : "완료", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CraftPrimaryButtonStyle())
                .disabled(completing)
                .accessibilityHint("이 묶음을 완료 처리하고 목록에서 뺍니다")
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
                if store.externalDetailLoading {
                    ProgressView()
                } else {
                    Image(systemName: "tray")
                        .font(.system(size: 24))
                        .foregroundColor(CraftTheme.textMuted)
                    Text("받은 메시지가 없습니다")
                        .font(.system(size: 13))
                        .foregroundColor(CraftTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(messages) { message in
                            messageRow(message).id(message.id)
                        }
                    }
                    .padding(16)
                }
                .onAppear { scrollToLast(proxy) }
                .onChange(of: messages.count) { _, _ in scrollToLast(proxy) }
            }
        }
    }

    private func messageRow(_ message: ExternalMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message.body.isEmpty ? "(내용 없음)" : message.body)
                .font(.system(size: 14))
                .foregroundColor(CraftTheme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(CraftTheme.bubbleIn, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.bubbleInBorder, lineWidth: 1))
            Text(message.displayDateTime)
                .font(.system(size: 11))
                .foregroundColor(CraftTheme.textMuted)
                .padding(.leading, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // 작성창 대신 안내 한 줄 (답장은 사이트에서)
    private var footerNote: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
            Text("알림으로 받은 내용만 보입니다. 답장은 '사이트 열기'로 \(thread?.channelLabel ?? "사이트") 메시지함에서 해 주세요.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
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

/// 채널 이름 꼬리표 (크몽 주황 · 숨고 청록)
struct ExternalChannelTag: View {
    let thread: ExternalThread
    var size: CGFloat = 10

    var body: some View {
        let color = CraftTheme.externalChannelColor(thread.channel)
        Text(thread.channelLabel)
            .font(.system(size: size, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// 외부 묶음 행 (데스크 RoomListView.externalRow): 채널 아이콘 · 제목 · 채널 · 공지 · 시간 / 미리보기 / 메시지 N건
struct ExternalThreadRow: View {
    let thread: ExternalThread

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            let color = CraftTheme.externalChannelColor(thread.channel)
            Image(systemName: thread.channelSymbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel(thread.channelLabel)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(thread.safeTitle)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(CraftTheme.textPrimary)
                        .lineLimit(1)
                    ExternalChannelTag(thread: thread, size: 10)
                    if !thread.actionable {
                        Text("공지")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(CraftTheme.textSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 4))
                    }
                    Spacer(minLength: 4)
                    Text(DateText.relative(thread.lastAt))
                        .font(.system(size: 12))
                        .foregroundColor(CraftTheme.textMuted)
                }
                Text(thread.preview.isEmpty ? "메시지 미리보기 없음" : thread.preview)
                    .font(.system(size: 13))
                    .foregroundColor(CraftTheme.textSecondary)
                    .lineLimit(1)
                Text("메시지 \(thread.messageCount)건")
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textMuted)
            }
        }
        .padding(.vertical, 9)
    }
}

/// 합치기: 같은 채널의 다른 묶음을 여러 개 골라 이 묶음(target)으로 옮긴다.
/// 크몽 알림엔 보낸 사람 정보가 없어 한 대화가 여러 묶음으로 쪼개진다 → 사람이 골라 합친다
struct ExternalMergeSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let target: ExternalThread
    @State private var picked: Set<Int> = []
    @State private var merging = false

    var body: some View {
        let candidates = ExternalPaths.mergeCandidates(store.externalThreads, target: target)
        NavigationStack {
            List {
                Section {
                    Text("고른 묶음의 메시지가 '\(target.safeTitle)'(으)로 옮겨지고, 고른 묶음은 목록에서 사라집니다.")
                        .font(.system(size: 13))
                        .foregroundColor(CraftTheme.textSecondary)
                }
                Section {
                    if candidates.isEmpty {
                        Text("합칠 수 있는 같은 채널 묶음이 없습니다")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                    }
                    ForEach(candidates) { thread in
                        Button {
                            if picked.contains(thread.id) { picked.remove(thread.id) } else { picked.insert(thread.id) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: picked.contains(thread.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .foregroundColor(picked.contains(thread.id) ? CraftTheme.accent : CraftTheme.textMuted)
                                ExternalThreadRow(thread: thread)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(CraftTheme.surfaceElevated)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CraftTheme.windowBg)
            .navigationTitle("묶음 합치기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(merging ? "합치는 중…" : "합치기 (\(picked.count))") {
                        merging = true
                        let sources = candidates.map(\.id).filter { picked.contains($0) }
                        Task {
                            await store.mergeExternal(into: target.id, from: sources)
                            merging = false
                            dismiss()
                        }
                    }
                    .disabled(picked.isEmpty || merging)
                }
            }
        }
    }
}
