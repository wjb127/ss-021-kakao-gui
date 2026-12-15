import SwiftUI

/// 외부 대화 붙여넣기 복원 (데스크 RestoreChatSheet, 관리자만). 크몽 등에서 복사한 대화 텍스트를 서버가 파싱해 추가한다
struct RestoreChatSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let room: Room

    @State private var rawText = ""
    @State private var mode = "append"
    @State private var busy = false
    @State private var confirmReplace = false
    @State private var errorMessage = ""

    private var empty: Bool { rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(room.name) · 크몽 등에서 복사한 대화 텍스트를 파싱해 추가합니다")
                    .font(.system(size: 12.5))
                    .foregroundColor(CraftTheme.textSecondary)

                Picker("복원 방식", selection: $mode) {
                    Text("이어붙이기 (안전)").tag("append")
                    Text("교체 (주의)").tag("replace")
                }
                .pickerStyle(.segmented)
                Text(mode == "append" ? "마지막 메시지 이후 이어붙이기 (안전)" : "기존 메시지 교체 (주의)")
                    .font(.system(size: 11.5))
                    .foregroundColor(mode == "append" ? CraftTheme.textMuted : CraftTheme.badgeRed)

                TextEditor(text: $rawText)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(maxHeight: .infinity)
                    .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.system(size: 12))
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
                    .disabled(busy || empty)
                }
            }
            .padding(16)
            .background(CraftTheme.windowBg)
            .navigationTitle("외부 대화 붙여넣기 복원")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
            .alert("기존 메시지를 모두 교체할까요?", isPresented: $confirmReplace) {
                Button("취소", role: .cancel) {}
                Button("교체 실행", role: .destructive) {
                    Task { await runRestore() }
                }
            } message: {
                Text("기존에 저장된 메시지가 삭제되고 붙여넣은 대화로 대체됩니다.")
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func runRestore() async {
        busy = true
        errorMessage = ""
        defer { busy = false }
        do {
            let count = try await store.restoreChat(room: room, rawText: rawText, mode: mode)
            store.showToast("\(count)개 메시지를 복원했습니다")
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
