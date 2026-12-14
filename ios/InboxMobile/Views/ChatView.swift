import SwiftUI

struct ChatView: View {
    @EnvironmentObject var store: MobileStore
    let room: Room
    @State private var draft = ""
    @State private var confirmSend = false
    @State private var sendError = ""
    @State private var sendWarning = ""
    @State private var showAuto = false

    private var rows: [ChatRow] { ChatLayout.rows(store.entries) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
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
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .defaultScrollAnchor(.bottom)
            .background(Color(red: 0.96, green: 0.965, blue: 0.97))
            .onChange(of: store.entries.last?.id) { _, last in
                if let last, !store.loadingOlder { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom) { composer }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.isAdmin {
                Button { showAuto = true } label: { Image(systemName: "bolt.horizontal.circle") }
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
            Button("보내기") { send() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(draft)
        }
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
                        confirmSend = true
                    } label: {
                        Image(systemName: store.sending ? "hourglass" : "arrow.up.circle.fill").font(.title2)
                    }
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
        let text = draft
        sendError = ""
        sendWarning = ""
        Task {
            switch await store.send(room: room, text: text) {
            case .sent:
                draft = ""
            case .failed(let message):
                sendError = message
            case .unknown:
                // 서버가 보냈을 수 있으므로 같은 글을 다시 보내지 않게 비운다
                draft = ""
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
            if row.showDate, let d = e.date {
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
                if e.is_from_me && row.showTime { time(e) }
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
                if !e.is_from_me && row.showTime { time(e) }
                if !e.is_from_me { Spacer(minLength: 48) }
            }
        }
        .frame(maxWidth: .infinity, alignment: e.is_from_me ? .trailing : .leading)
        .padding(.top, 3)
    }

    private func time(_ e: Entry) -> some View {
        Text(e.date.map { DateText.time.string(from: $0) } ?? "")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}
