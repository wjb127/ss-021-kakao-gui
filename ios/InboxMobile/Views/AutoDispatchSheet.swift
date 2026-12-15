import SwiftUI

struct AutoDispatchSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let room: Room
    @State private var state: AutoState?
    @State private var busy = false
    @State private var note = ""
    /// 누른 값을 응답 전까지 먼저 보여준다 (토글 깜빡임 방지). 응답이 오면 비운다
    @State private var pending: [String: Bool] = [:]
    /// 상태를 못 받았을 때의 문구. nil 이면 불러오는 중
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            Form {
                if let s = state {
                    if !s.master {
                        Section { Text("설정의 전체 스위치가 꺼져 있어요.").foregroundStyle(CraftTheme.badgeAmberText) }
                    }
                    if s.projectPaths.isEmpty {
                        Section { Text("연결된 프로젝트가 없어 켤 수 없어요.").foregroundStyle(.secondary) }
                    }
                    Section("이 방") {
                        toggle("enabled", "자동 처리", "새 메시지를 2분 모아 프로젝트 세션에 넣어요", s.enabled,
                               disabled: s.projectPaths.isEmpty && !s.enabled)
                        toggle("deploy", "자동배포", "끝나면 배포까지 해요", s.deploy, disabled: !s.enabled)
                        toggle("replyOnly", "응대문구만", "구현 없이 응대문구와 할 일만 만들어요", s.replyOnly ?? false,
                               disabled: !s.enabled)
                    }
                    Section {
                        Button("지금 실행") { act(["action": "run_now"]) }.disabled(busy || !s.enabled)
                        Button("대기 취소", role: .destructive) { act(["action": "cancel"]) }.disabled(busy)
                    }
                    if !note.isEmpty {
                        Section { Text(note).font(.footnote) }
                    }
                } else if let loadError {
                    Section {
                        Text(loadError).foregroundStyle(CraftTheme.badgeRed)
                        Button("다시 시도") { Task { await load() } }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("자동 처리")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("닫기") { dismiss() } }
            .task { await load() }
        }
    }

    private func load() async {
        loadError = nil
        if let next = await store.autoState(room: room) {
            state = next
        } else {
            loadError = store.issue.isEmpty ? "자동 처리 상태를 불러오지 못했어요." : store.issue
        }
    }

    private func toggle(
        _ key: String,
        _ title: String,
        _ hint: String,
        _ value: Bool,
        disabled: Bool
    ) -> some View {
        Toggle(isOn: Binding(get: { pending[key] ?? value }, set: { next in
            pending[key] = next
            act([key: next])
        })) {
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
            pending = [:]
            busy = false
        }
    }
}
