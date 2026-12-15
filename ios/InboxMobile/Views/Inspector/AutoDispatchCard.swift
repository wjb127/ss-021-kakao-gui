import SwiftUI
import UIKit

/// 정보 패널: 이 방의 고객 메시지 자동 처리 / 자동배포 / 응대문구만 (데스크 AutoDispatchCard 와 같은 문구·조건·API)
struct AutoDispatchCard: View {
    @EnvironmentObject var store: MobileStore
    let room: Room

    @State private var state: AutoState?
    @State private var busy = false
    @State private var note = ""
    @State private var mappingCopied = ""
    @State private var actionNote = ""
    @State private var now = Date()
    /// 누른 값을 응답 전까지 먼저 보여준다 (토글이 되돌아갔다 켜지는 깜빡임 방지). 응답이 오면 비운다
    @State private var pending: [String: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("고객 메시지 자동 처리")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(CraftTheme.textSecondary)

            toggleRow(
                key: "enabled",
                title: "자동 처리",
                hint: "새 메시지를 2분 모아 프로젝트 세션에 /st (없으면 새 세션 /km)",
                isOn: state?.enabled ?? false,
                disabled: !store.isAdmin || busy || state == nil || (noProject && state?.enabled != true)
            ) { value in Task { await update(["enabled": value]) } }

            toggleRow(
                key: "deploy",
                title: "자동배포",
                hint: "끄면 빌드까지만 하고 배포는 세션에서 내가 승인",
                isOn: state?.deploy ?? false,
                disabled: !store.isAdmin || busy || state?.enabled != true
            ) { value in Task { await update(["deploy": value]) } }

            toggleRow(
                key: "replyOnly",
                title: "응대문구만",
                hint: "구현·커밋·배포 없이 /kr 로 응대문구와 할 일만 (켜면 자동배포는 꺼짐)",
                isOn: state?.replyOnly ?? false,
                disabled: !store.isAdmin || busy || state?.enabled != true
            ) { value in Task { await update(["replyOnly": value]) } }

            if noProject {
                warning("프로젝트 경로를 먼저 연결해야 켤 수 있어요")
            } else if let state, state.enabled, !state.master {
                warning("설정의 전체 스위치가 꺼져 있어 지금은 동작하지 않아요")
            }
            if !note.isEmpty { warning(note) }

            if let state, !state.projectPaths.isEmpty, let st = state.status {
                statusBox(st, master: state.master)
            }

            // 프로젝트 세션에 붙여 넣으면 이 방을 그 프로젝트에 연결하고 /km save 까지 하게 하는 프롬프트
            Button(mappingCopied.isEmpty ? "매핑 요청 복사" : mappingCopied) {
                Task { await copyMappingPrompt() }
            }
            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
            .accessibilityHint("프로젝트 세션에 붙여 넣으면 이 방을 그 프로젝트에 연결하고 /km save 까지 한다")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .craftCard()
        .task(id: room.id) {
            await load()
            // 10초마다 상태(대기열·세션)를 다시 읽고, 남은 시간은 1초마다 다시 그린다 (데스크와 같음)
            var count = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                now = Date()
                count += 1
                if count % 10 == 0 { await refresh() }
            }
        }
    }

    private var noProject: Bool { state.map { $0.projectPaths.isEmpty } ?? false }

    private func statusBox(_ st: AutoStatus, master: Bool) -> some View {
        let q = st.queue
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(q == nil ? CraftTheme.badgeGreenText : CraftTheme.highlight).frame(width: 7, height: 7)
                Text(AutoStatusText.headline(st, now: now))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AutoStatusText.detail(st, now: now))
                .font(.system(size: 11))
                .foregroundColor(CraftTheme.textMuted)
            HStack(spacing: 6) {
                Button("지금 실행") { Task { await update(["action": "run_now"]) } }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    .disabled(!store.isAdmin || busy || noProject || st.running || !master)
                    .accessibilityHint("2분 대기를 건너뛰고 지금 세션에 넣는다 (세션이 일하는 중이면 끝난 뒤 넣는다)")
                Button("대기 취소") { Task { await update(["action": "cancel"]) } }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    .disabled(!store.isAdmin || busy || q == nil || st.running)
                Spacer()
            }
            if !actionNote.isEmpty {
                Text(actionNote)
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.accent)
            }
            ForEach(st.log, id: \.self) { l in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(DateText.parse(l.at).map { DateText.autoLogClock.string(from: $0) } ?? "")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(CraftTheme.textMuted)
                        Text(l.label)
                            .font(.system(size: 11))
                            .foregroundColor(logColor(l.outcome))
                            .lineLimit(1)
                    }
                    // 데스크는 마우스를 올리면 보이는 설명. 아이폰은 아래에 작게
                    if !l.detail.isEmpty {
                        Text(l.detail)
                            .font(.system(size: 10))
                            .foregroundColor(CraftTheme.textMuted)
                            .lineLimit(2)
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(CraftTheme.textMuted.opacity(0.08)))
    }

    private func logColor(_ outcome: String) -> Color {
        if outcome.hasPrefix("sent_") { return CraftTheme.textPrimary }
        if outcome == "already_replied" || outcome == "cancelled" { return CraftTheme.textMuted }
        return CraftTheme.badgeAmberText
    }

    private func toggleRow(key: String, title: String, hint: String, isOn: Bool, disabled: Bool, onChange: @escaping (Bool) -> Void) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                Text(hint)
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(get: { pending[key] ?? isOn }, set: { next in
                pending[key] = next
                onChange(next)
            }))
                .labelsHidden()
                .disabled(disabled)
        }
    }

    private func warning(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundColor(CraftTheme.badgeAmberText)
    }

    private func load() async {
        state = nil
        note = ""
        actionNote = ""
        do {
            state = try await store.autoState(room: room)
        } catch {
            note = error.localizedDescription
        }
    }

    /// 화면 깜빡임 없이 조용히 다시 읽기 (실패해도 이전 상태 유지)
    private func refresh() async {
        if let next = try? await store.autoState(room: room) { state = next }
    }

    private func copyMappingPrompt() async {
        do {
            UIPasteboard.general.string = try await store.mappingPrompt(room: room)
            mappingCopied = "✓ 복사됨"
        } catch {
            mappingCopied = "복사 실패"
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        mappingCopied = ""
    }

    private func update(_ change: [String: Any]) async {
        busy = true
        defer {
            busy = false
            pending = [:]
        }
        do {
            let next = try await store.updateAuto(room: room, change)
            state = next
            note = ""
            if let r = next.actionResult { actionNote = r.message }
        } catch {
            note = error.localizedDescription
        }
    }
}
