import SwiftUI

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
                            .font(.footnote)
                            .padding(.vertical, 8)
                            .disabled(store.loadingOlder)
                        }
                        ForEach(rows) { row in
                            BubbleRow(row: row).id(row.id)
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
            .background(Color(red: 0.96, green: 0.965, blue: 0.97))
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
        .safeAreaInset(edge: .bottom) { composer }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.isAdmin {
                Button { showAuto = true } label: { Image(systemName: "bolt.horizontal.circle") }
                    .accessibilityLabel("자동 처리")
            }
        }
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

    @ViewBuilder private var composer: some View {
        if store.isAdmin && room.canSendKakao {
            VStack(spacing: 4) {
                if !sendError.isEmpty {
                    Text(sendError).font(.caption).foregroundStyle(.red)
                }
                if !sendWarning.isEmpty {
                    Text(sendWarning).font(.caption).foregroundStyle(.orange)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    // 엔터는 줄바꿈만 한다. 발송은 오른쪽 버튼 → 확인창 경로로만 간다
                    TextField("메시지", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        pendingText = draft
                        confirmSend = true
                    } label: {
                        Image(systemName: store.sending ? "hourglass" : "arrow.up.circle.fill").font(.title2)
                    }
                    .accessibilityLabel(store.sending ? "보내는 중" : "보내기")
                    .disabled(store.sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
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
                // 서버가 보냈을 수 있으므로 같은 글을 다시 보내지 않게 비운다
                if draft == text { draft = "" }
                sendWarning = "보냈는지 확인하지 못했어요. 대화에 안 보이면 다시 써 주세요."
            }
        }
    }
}

private struct BubbleRow: View {
    let row: ChatRow

    var body: some View {
        let e = row.entry
        VStack(alignment: e.is_from_me ? .trailing : .leading, spacing: 3) {
            if row.showDate, let d = row.date {
                Text(DateText.dayLabel.string(from: d))
                    .font(.caption2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.06), in: Capsule())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            if row.showSender {
                Text(e.senderDisplay).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            HStack(alignment: .bottom, spacing: 4) {
                if e.is_from_me { Spacer(minLength: 48) }
                if e.is_from_me && row.showTime { time }
                Text(e.bodyText)
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(e.is_from_me ? Color.white : Color.primary)
                    .background(
                        e.is_from_me ? Color(red: 0.16, green: 0.35, blue: 0.67) : Color.white,
                        in: RoundedRectangle(cornerRadius: 14)
                    )
                if !e.is_from_me && row.showTime { time }
                if !e.is_from_me { Spacer(minLength: 48) }
            }
        }
        .frame(maxWidth: .infinity, alignment: e.is_from_me ? .trailing : .leading)
        .padding(.top, 3)
    }

    private var time: some View {
        Text(row.date.map { DateText.time.string(from: $0) } ?? "")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}
