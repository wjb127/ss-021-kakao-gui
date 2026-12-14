import SwiftUI

struct AutoDispatchSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let room: Room
    @State private var state: AutoState?
    @State private var busy = false
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                if let s = state {
                    if !s.master {
                        Section { Text("설정의 전체 스위치가 꺼져 있어요.").foregroundStyle(.orange) }
                    }
                    if s.projectPaths.isEmpty {
                        Section { Text("연결된 프로젝트가 없어 켤 수 없어요.").foregroundStyle(.secondary) }
                    }
                    Section("이 방") {
                        toggle("자동 처리", "새 메시지를 2분 모아 프로젝트 세션에 넣어요", s.enabled,
                               disabled: s.projectPaths.isEmpty && !s.enabled) { ["enabled": $0] }
                        toggle("자동배포", "끝나면 배포까지 해요", s.deploy, disabled: !s.enabled) { ["deploy": $0] }
                        toggle("응대문구만", "구현 없이 응대문구와 할 일만 만들어요", s.replyOnly ?? false,
                               disabled: !s.enabled) { ["replyOnly": $0] }
                    }
                    Section {
                        Button("지금 실행") { act(["action": "run_now"]) }.disabled(busy || !s.enabled)
                        Button("대기 취소", role: .destructive) { act(["action": "cancel"]) }.disabled(busy)
                    }
                    if !note.isEmpty {
                        Section { Text(note).font(.footnote) }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("자동 처리")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("닫기") { dismiss() } }
            .task { state = await store.autoState(room: room) }
        }
    }

    private func toggle(
        _ title: String,
        _ hint: String,
        _ value: Bool,
        disabled: Bool,
        change: @escaping (Bool) -> [String: Any]
    ) -> some View {
        Toggle(isOn: Binding(get: { value }, set: { act(change($0)) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(busy || disabled)
    }

    private func act(_ change: [String: Any]) {
        busy = true
        Task {
            if let next = await store.updateAuto(room: room, change) {
                state = next
                note = next.actionResult?.message ?? ""
            } else {
                note = store.issue
            }
            busy = false
        }
    }
}
