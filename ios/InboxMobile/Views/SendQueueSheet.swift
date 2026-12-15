import SwiftUI

/// 보낼 문구 승인 대기열 (관리자만). AI 가 /kakao-inbox send 로 올린 문구를 보내기·고치기·버리기 한다.
/// 보내기는 확인창을 거친다. 서버는 화면에 보인 원문(해시)과 대조한 뒤에만 보낸다
struct SendQueueSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss

    @State private var drafts: [Int: String] = [:]
    @State private var confirmItem: SendQueueItem?
    @State private var busyId: Int?
    @State private var notice = ""
    @State private var noticeIsError = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !store.sendQueueSendEnabled {
                        Text("설정에서 '카톡·메일 답장 발송'이 꺼져 있어 보낼 수 없어요. 버리기만 돼요.")
                            .font(.footnote)
                            .foregroundStyle(CraftTheme.badgeAmberText)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CraftTheme.badgeAmberBg, in: RoundedRectangle(cornerRadius: 8))
                    }
                    if !notice.isEmpty {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(noticeIsError ? CraftTheme.badgeRed : CraftTheme.textSecondary)
                    }
                    if store.sendQueue.isEmpty {
                        Text("승인을 기다리는 문구가 없어요.")
                            .foregroundStyle(CraftTheme.textMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    ForEach(store.sendQueue) { item in
                        card(item)
                    }
                }
                .padding(16)
            }
            .background(CraftTheme.inspectorBg)
            .navigationTitle("보낼 문구 승인")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
            .confirmationDialog(
                confirmTitle,
                isPresented: Binding(get: { confirmItem != nil }, set: { if !$0 { confirmItem = nil } }),
                titleVisibility: .visible,
                presenting: confirmItem
            ) { item in
                Button("보내기", role: .destructive) {
                    let text = drafts[item.id] ?? item.text
                    Task { await send(item, text: text) }
                }
                Button("취소", role: .cancel) {}
            } message: { _ in
                Text("보내면 되돌릴 수 없어요.")
            }
            .task {
                // 열려 있는 동안 10초마다 새로 읽는다
                while !Task.isCancelled {
                    await store.loadSendQueue()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    private var confirmTitle: String {
        guard let item = confirmItem else { return "" }
        let edited = (drafts[item.id] ?? item.text) != item.text
        return "「\(item.roomName)」에 \(edited ? "고친 문구를" : "이 문구를") 지금 보낼까요?"
    }

    @ViewBuilder
    private func card(_ item: SendQueueItem) -> some View {
        let text = drafts[item.id] ?? item.text
        let edited = text != item.text
        let busy = busyId == item.id
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.roomName.isEmpty ? item.chatId : item.roomName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CraftTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Self.statusLabel(item.status))
                    .font(.caption)
                    .foregroundStyle(item.isPending ? CraftTheme.textMuted : CraftTheme.badgeRed)
            }
            Text([DateText.relative(item.createdAt), item.source].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption2)
                .foregroundStyle(CraftTheme.textMuted)
                .lineLimit(1)
            if item.isPending {
                TextEditor(text: Binding(
                    get: { drafts[item.id] ?? item.text },
                    set: { drafts[item.id] = $0 }
                ))
                .font(.callout)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
            } else {
                Text(item.text)
                    .font(.callout)
                    .foregroundStyle(CraftTheme.textPrimary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
            }
            if let error = item.error {
                Text("\(error) — 카톡에서 실제로 나갔는지 확인해 주세요.")
                    .font(.caption)
                    .foregroundStyle(CraftTheme.badgeRed)
            }
            HStack(spacing: 8) {
                if item.isPending {
                    Button(busy ? "보내는 중…" : (edited ? "고친 문구로 보내기" : "보내기")) {
                        confirmItem = item
                    }
                    .buttonStyle(CraftPrimaryButtonStyle())
                    .disabled(busy || !store.sendQueueSendEnabled || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if edited {
                        Button("원래대로") { drafts[item.id] = nil }
                            .buttonStyle(CraftSecondaryButtonStyle())
                            .disabled(busy)
                    }
                }
                Spacer(minLength: 0)
                Button("버리기") { Task { await discard(item) } }
                    .buttonStyle(CraftSecondaryButtonStyle())
                    .disabled(busy)
            }
        }
        .craftCard()
    }

    static func statusLabel(_ status: String) -> String {
        switch status {
        case "pending": return "승인 대기"
        case "sending": return "보내는 중 (결과 모름)"
        case "failed": return "실패 (결과 모름)"
        default: return status
        }
    }

    private func send(_ item: SendQueueItem, text: String) async {
        busyId = item.id
        defer { busyId = nil }
        switch await store.sendQueued(item, text: text) {
        case .sent:
            drafts[item.id] = nil
            noticeIsError = false
            notice = "「\(item.roomName)」에 보냈어요"
        case .failed(let message):
            noticeIsError = true
            notice = message
        case .unknown:
            noticeIsError = true
            notice = "응답을 받지 못했어요. 카톡에서 실제로 나갔는지 확인해 주세요. 다시 보내지 마세요."
        }
    }

    private func discard(_ item: SendQueueItem) async {
        busyId = item.id
        defer { busyId = nil }
        if let error = await store.discardQueued(item) {
            noticeIsError = true
            notice = error
        } else {
            drafts[item.id] = nil
            noticeIsError = false
            notice = "버렸어요"
        }
    }
}
