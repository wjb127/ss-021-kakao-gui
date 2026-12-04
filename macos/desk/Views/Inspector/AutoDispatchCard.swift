import SwiftUI

/// 오른쪽 패널: 이 방의 고객 메시지 자동 처리 / 자동배포 토글 (웹 '연동' 탭과 같은 /api/auto-dispatch)
struct AutoDispatchCard: View {
    @ObservedObject var inbox: InboxStore
    let room: Room

    private struct AutoState: Decodable {
        let enabled: Bool
        let deploy: Bool
        let master: Bool
        let projectPaths: [String]
    }

    @State private var state: AutoState?
    @State private var busy = false
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("고객 메시지 자동 처리")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(CraftTheme.textSecondary)

            toggleRow(
                title: "자동 처리",
                hint: "새 메시지를 2분 모아 프로젝트 세션에 /st (없으면 새 세션 /km)",
                isOn: state?.enabled ?? false,
                disabled: !inbox.admin || busy || state == nil || (noProject && state?.enabled != true)
            ) { value in Task { await update(["enabled": value]) } }

            toggleRow(
                title: "자동배포",
                hint: "끄면 빌드까지만 하고 배포는 세션에서 내가 승인",
                isOn: state?.deploy ?? false,
                disabled: !inbox.admin || busy || state?.enabled != true
            ) { value in Task { await update(["deploy": value]) } }

            if noProject {
                warning("프로젝트 경로를 먼저 연결해야 켤 수 있어요")
            } else if let state, state.enabled, !state.master {
                warning("설정의 전체 스위치가 꺼져 있어 지금은 동작하지 않아요")
            }
            if !note.isEmpty { warning(note) }
        }
        .craftCard()
        .task(id: room.id) { await load() }
    }

    private var noProject: Bool { state.map { $0.projectPaths.isEmpty } ?? false }

    private func toggleRow(title: String, hint: String, isOn: Bool, disabled: Bool, onChange: @escaping (Bool) -> Void) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundColor(CraftTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(get: { isOn }, set: { onChange($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private func warning(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundColor(.orange)
    }

    private func load() async {
        state = nil
        note = ""
        let encoded = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
        do {
            state = try JSONDecoder().decode(AutoState.self, from: await inbox.request("/api/auto-dispatch?chatId=\(encoded)"))
        } catch {
            note = error.localizedDescription
        }
    }

    private func update(_ patch: [String: Any]) async {
        busy = true
        defer { busy = false }
        var body = patch
        body["chatId"] = room.id
        do {
            state = try JSONDecoder().decode(AutoState.self, from: await inbox.request("/api/auto-dispatch", body: body))
            note = ""
        } catch {
            note = error.localizedDescription
        }
    }
}
