import SwiftUI

struct RestoreChatSheet: View {
    @ObservedObject var inbox: InboxStore
    let room: Room
    @Environment(\.dismiss) private var dismiss

    @State private var rawText = ""
    @State private var mode = "append"
    @State private var busy = false
    @State private var confirmReplace = false
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("외부 대화 붙여넣기 복원")
                        .font(.system(size: 15, weight: .bold))
                    Text("\(room.safeName) · 크몽 등에서 복사한 대화 텍스트를 파싱해 추가합니다")
                        .font(.system(size: 11.5))
                        .foregroundColor(CraftTheme.textSecondary)
                }
                Spacer()
                Button("닫기") { dismiss() }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
            }

            Picker("복원 방식", selection: $mode) {
                Text("마지막 메시지 이후 이어붙이기 (안전)").tag("append")
                Text("기존 메시지 교체 (주의)").tag("replace")
            }
            .pickerStyle(.segmented)

            TextEditor(text: $rawText)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 240)
                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))

            if !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.badgeRed)
            }

            HStack {
                Spacer()
                Button("취소") { dismiss() }
                    .buttonStyle(CraftSecondaryButtonStyle())
                Button(busy ? "파싱 중…" : "대화 복원 실행") {
                    if mode == "replace" {
                        confirmReplace = true
                    } else {
                        Task { await runRestore() }
                    }
                }
                .buttonStyle(CraftPrimaryButtonStyle())
                .disabled(busy || rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 580, height: 430)
        .background(CraftTheme.windowBg)
        .alert("기존 메시지를 모두 교체할까요?", isPresented: $confirmReplace) {
            Button("취소", role: .cancel) {}
            Button("교체 실행", role: .destructive) {
                Task { await runRestore() }
            }
        } message: {
            Text("기존에 저장된 메시지가 삭제되고 붙여넣은 대화로 대체됩니다.")
        }
    }

    private func runRestore() async {
        busy = true
        errorMessage = ""
        defer { busy = false }
        do {
            struct Resp: Decodable { let count: Int; let skipped: Int? }
            let data = try await inbox.request("/api/parse-kmong", body: [
                "chatId": room.id,
                "rawText": rawText,
                "mode": mode
            ])
            let res = try JSONDecoder().decode(Resp.self, from: data)
            await inbox.read(room.id)
            inbox.showToast("\(res.count)개 메시지를 복원했습니다")
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
