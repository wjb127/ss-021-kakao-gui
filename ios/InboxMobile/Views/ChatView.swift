import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: MobileStore
    let room: Room
    @State private var draft = ""
    /// 보내기 버튼을 누른 순간의 글. 확인창 문구와 실제 발송은 이것만 쓴다
    @State private var pendingText = ""
    @State private var confirmSend = false
    @State private var sendError = ""
    @State private var sendWarning = ""
    @State private var showAuto = false
    /// store.entries 가 바뀔 때만 다시 계산한다 (body 마다 날짜 파싱 방지)
    @State private var rows: [ChatRow] = []
    /// 맨 아래 표식이 보이는지. 위로 올려 읽는 중이면 새 메시지가 와도 끌어내리지 않는다
    @State private var atBottom = true
    /// 대화창 너비. 말풍선 최대 너비(약 75%)를 행마다 재지 않고 여기서 한 번 잰다
    @State private var feedWidth: CGFloat = 390

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    // 방을 옮긴 직후 첫 프레임에 이전 방 메시지가 보이지 않게, 이 방이 현재 방일 때만 그린다
                    if store.currentRoomID == room.id {
                        if store.hasMore {
                            Button(store.loadingOlder ? "불러오는 중" : "이전 메시지 더 보기") {
                                Task { await store.loadMessages(room: room, older: true) }
                            }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                            .padding(.vertical, 8)
                            .disabled(store.loadingOlder)
                        }
                        ForEach(rows) { row in
                            BubbleRow(row: row, maxBubbleWidth: max(220, feedWidth * 0.75)).id(row.id)
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                        .onAppear { atBottom = true }
                        .onDisappear { atBottom = false }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .background(CraftTheme.chatBg)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { feedWidth = $0 }
            // 다른 방 entries 로 rows 를 채우지 않는다 (방 전환 직후 이전 방 메시지가 비치지 않게)
            .onChange(of: store.entries, initial: true) { _, e in
                rows = store.currentRoomID == room.id ? ChatLayout.rows(e) : []
            }
            // rows 가 갱신된 뒤에 스크롤해야 새 행 id 가 화면에 있다
            .onChange(of: rows.last?.id) { _, last in
                guard let last, !store.loadingOlder else { return }
                if atBottom || rows.last?.entry.is_from_me == true {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if !store.issue.isEmpty { IssueBanner(text: store.issue) }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            if store.isAdmin {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAuto = true } label: { Image(systemName: "bolt.horizontal.circle") }
                        .accessibilityLabel("자동 처리")
                }
            }
        }
        .toolbarBackground(CraftTheme.chatBg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // 대화창에서는 작성창 자리를 위해 하단 탭을 숨긴다
        .toolbar(.hidden, for: .tabBar)
        .sheet(isPresented: $showAuto) { AutoDispatchSheet(room: room) }
        .task {
            // 방 전환 시 목록 비우기·늦게 온 다른 방 응답 버리기는 store 가 맡는다
            await store.loadMessages(room: room)
            // 대화창이 떠 있는 동안 5초마다 새 메시지를 받는다 (이전 메시지·발송 중에는 그 회차를 건너뜀)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { break }
                if store.loadingOlder || store.sending { continue }
                await store.loadMessages(room: room)
            }
        }
        .confirmationDialog("이 방에 카톡으로 보낼까요?", isPresented: $confirmSend, titleVisibility: .visible) {
            Button("보내기", role: .destructive) { send() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(Self.preview(pendingText))
        }
    }

    /// 확인창 문구: 200자 넘으면 앞 200자 + 전체 글자 수
    static func preview(_ text: String) -> String {
        text.count > 200 ? String(text.prefix(200)) + "… (전체 \(text.count)자)" : text
    }

    /// 대화창 머리: 채널 배지 · 방 이름 · 분류 배지 / "N명 · 메시지 N개"
    private var header: some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                ChannelBadge(channel: room.channel, size: 20)
                Text(room.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1)
                if let label = room.categoryLabel {
                    Text(label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(room.category == "client" ? CraftTheme.badgeBlueText : CraftTheme.badgeGreenText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            room.category == "client" ? CraftTheme.badgeBlueBg : CraftTheme.badgeGreenBg,
                            in: RoundedRectangle(cornerRadius: 4)
                        )
                }
            }
            HStack(spacing: 4) {
                Text("\(room.member_count)명 · 메시지 \(max(store.totalMessages, rows.count))개")
                if store.syncPending {
                    Text("· 동기화 중…").foregroundColor(CraftTheme.accent)
                }
            }
            .font(.system(size: 11.5))
            .foregroundColor(CraftTheme.textSecondary)
            .lineLimit(1)
        }
    }

    /// 하단: 카톡 작성창(관리자·카톡 방) 또는 문자 방 읽기 전용 안내. 메일 답장창은 다음 묶음
    @ViewBuilder private var bottomBar: some View {
        if store.isAdmin && room.canSendKakao {
            composer
        } else if room.channel == .sms {
            HStack(spacing: 6) {
                ChannelBadge(channel: room.channel, size: 15)
                Text("문자 방은 읽기 전용 · 답장은 아이폰 메시지 앱에서")
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textMuted)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(CraftTheme.surfaceElevated)
            .overlay(alignment: .top) { Rectangle().fill(CraftTheme.border).frame(height: 1) }
        }
    }

    /// 데스크 DeskComposerBar 모양. 발송은 보내기 버튼 → 확인창 경로로만 간다
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !sendError.isEmpty {
                Text(sendError)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.badgeRed)
                    .textSelection(.enabled)
                    .padding(.horizontal, 4)
            }
            if !sendWarning.isEmpty {
                Text(sendWarning)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.badgeAmberText)
                    .padding(.horizontal, 4)
            }
            VStack(spacing: 6) {
                // 엔터는 줄바꿈만 한다
                TextField("\(room.name)에게 답변 입력…", text: $draft, axis: .vertical)
                    .font(.system(size: 15))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1...5)
                    .padding(.vertical, 4)
                HStack(spacing: 6) {
                    ChannelBadge(channel: .kakao, size: 15)
                    Text("카카오톡으로 보냄")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Text("· 발송 전 확인창")
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                        .lineLimit(1)
                    Spacer()
                    Button(store.sending ? "보내는 중" : "보내기") {
                        pendingText = draft
                        confirmSend = true
                    }
                    .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                    .disabled(store.sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(CraftTheme.borderStrong, lineWidth: 1))
            .shadow(color: CraftTheme.cardShadow, radius: 2, y: 1)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(CraftTheme.chatBg)
        .overlay(alignment: .top) { Rectangle().fill(CraftTheme.border).frame(height: 1) }
    }

    /// 확인창의 "보내기" 에서만 호출된다
    private func send() {
        let text = pendingText
        sendError = ""
        sendWarning = ""
        Task {
            switch await store.send(room: room, text: text) {
            case .sent:
                // 발송 중에 새로 쓴 글은 지우지 않는다
                if draft == text { draft = "" }
            case .failed(let message):
                sendError = message
            case .unknown:
                // 서버는 확실한 실패도 500 으로 주므로 글은 남긴다. 다시 보내도 확인창을 거친다
                sendWarning = "보냈는지 확인하지 못했어요. 대화에 보이면 글을 지우고, 안 보이면 다시 보내 주세요."
            }
        }
    }
}

/// 데스크 BubbleFeedView 모양의 말풍선 한 줄
private struct BubbleRow: View {
    let row: ChatRow
    let maxBubbleWidth: CGFloat

    var body: some View {
        let e = row.entry
        VStack(alignment: e.is_from_me ? .trailing : .leading, spacing: 3) {
            if row.showDate, let d = row.date {
                Text(DateText.dayLabel.string(from: d))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(CraftTheme.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(CraftTheme.surfaceMuted, in: Capsule())
                    .overlay(Capsule().stroke(CraftTheme.border, lineWidth: 1))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            if e.type == "system" {
                Text(e.text.isEmpty ? "[\(e.type)]" : MessageText.normalized(e.text))
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            } else {
                if row.showSender {
                    Text(e.senderDisplay)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                        .padding(.leading, 4)
                        .padding(.top, 6)
                }
                bubble(e)
                    .frame(maxWidth: maxBubbleWidth, alignment: e.is_from_me ? .trailing : .leading)
                if row.showTime {
                    // 시각은 말풍선 밖 아래
                    Text(row.date.map { DateText.time.string(from: $0) } ?? "")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(CraftTheme.textMuted)
                        .padding(.horizontal, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: e.is_from_me ? .trailing : .leading)
        .padding(.top, 3)
    }

    private func bubble(_ e: Entry) -> some View {
        let textColor = e.is_from_me ? CraftTheme.bubbleOutText : CraftTheme.textPrimary
        let body = e.bubbleText
        return VStack(alignment: .leading, spacing: 4) {
            if let quote = e.reply {
                Text("↪ \(quote.senderName ?? "원문"): \(Self.clippedQuote(quote.text))")
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textSecondary)
                    .lineLimit(2)
            }
            if e.is_deleted == true {
                Text("삭제됨 · 원문 보존")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.badgeRed)
            }
            if e.is_edited == true {
                Text("수정됨")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textMuted)
            }
            if !body.isEmpty {
                Text(body)
                    .font(.system(size: 15))
                    .foregroundColor(textColor)
                    .textSelection(.enabled)
            }
            if e.hasMedia {
                AttachmentPlaceholder(entry: e)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(e.is_from_me ? CraftTheme.bubbleOut : CraftTheme.bubbleIn, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(e.is_from_me ? CraftTheme.bubbleOutBorder : CraftTheme.bubbleInBorder, lineWidth: 1)
        )
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button {
                UIPasteboard.general.string = Self.copyText(e)
            } label: {
                Label("복사", systemImage: "doc.on.doc")
            }
        }
    }

    /// 인용 한 줄: 줄바꿈을 공백으로, 90자 넘으면 89자 + …
    static func clippedQuote(_ text: String) -> String {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ")
        return flat.count > 90 ? String(flat.prefix(89)) + "…" : flat
    }

    /// 복사할 글: 본문, 첨부만 있으면 [첨부 이름]
    static func copyText(_ e: Entry) -> String {
        let body = e.bubbleText
        if e.hasMedia { return body.isEmpty ? "[\(e.mediaTitle)]" : body + "\n[\(e.mediaTitle)]" }
        return body
    }
}

/// 첨부 자리표시 카드 (종류 아이콘 + 제목). 실제 사진 표시는 다음 묶음
private struct AttachmentPlaceholder: View {
    let entry: Entry

    private var symbol: String {
        if entry.isPhoto { return "photo" }
        switch entry.type {
        case "video": return "video"
        case "audio": return "waveform"
        default: return "doc"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(CraftTheme.accent)
                .frame(width: 30, height: 30)
                .background(CraftTheme.accentSoft, in: RoundedRectangle(cornerRadius: 7))
            Text(entry.mediaTitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(CraftTheme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(minWidth: 180)
        .background(CraftTheme.surfaceElevated.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
    }
}
