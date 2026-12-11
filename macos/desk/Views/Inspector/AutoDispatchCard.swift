import SwiftUI

/// 오른쪽 패널: 이 방의 고객 메시지 자동 처리 / 자동배포 / 응대문구만 토글 (웹 '연동' 탭과 같은 /api/auto-dispatch)
struct AutoDispatchCard: View {
    @ObservedObject var inbox: InboxStore
    let room: Room

    private struct Queue: Decodable {
        let firstSeenAt: String
        let dueAt: String
        let attempts: Int
        let spawnedAt: String?
        let busyNoticed: Bool
    }
    private struct LogEntry: Decodable, Hashable {
        let at: String
        let outcome: String
        let label: String
        let detail: String
    }
    private struct Status: Decodable {
        let waitSec: Int
        let lastTickAt: String?
        let running: Bool
        let session: String
        let queue: Queue?
        let log: [LogEntry]
    }
    private struct ActionResult: Decodable {
        let ok: Bool
        let message: String
    }
    private struct AutoState: Decodable {
        let enabled: Bool
        let deploy: Bool
        let replyOnly: Bool?
        let master: Bool
        let projectPaths: [String]
        let status: Status?
        let actionResult: ActionResult?
    }

    @State private var state: AutoState?
    @State private var busy = false
    @State private var note = ""
    @State private var mappingCopied = ""
    @State private var actionNote = ""
    @State private var now = Date()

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

            toggleRow(
                title: "응대문구만",
                hint: "구현·커밋·배포 없이 /kr 로 응대문구와 할 일만 (켜면 자동배포는 꺼짐)",
                isOn: state?.replyOnly ?? false,
                disabled: !inbox.admin || busy || state?.enabled != true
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
            HStack(spacing: 6) {
                Button(mappingCopied.isEmpty ? "매핑 요청 복사" : mappingCopied) {
                    Task { await copyMappingPrompt() }
                }
                .controlSize(.small)
                .help("프로젝트 세션에 붙여 넣으면 이 방을 그 프로젝트에 연결하고 /km save 까지 한다")
                Spacer()
            }
        }
        .craftCard()
        .task(id: room.id) {
            await load()
            // 10초마다 상태(대기열·세션)를 다시 읽고, 남은 시간은 1초마다 다시 그린다
            var count = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                now = Date()
                count += 1
                if count % 10 == 0 { await refresh() }
            }
        }
    }

    private func statusBox(_ st: Status, master: Bool) -> some View {
        let q = st.queue
        let due = q.flatMap { DateParsing.parseISO($0.dueAt) }
        let left = due.map { max(0, Int(ceil($0.timeIntervalSince(now)))) } ?? 0
        var text = "대기 없음"
        if st.running { text = "지금 세션에 넣는 중" }
        else if q != nil && left > 0 { text = "\(left / 60)분 \(String(format: "%02d", left % 60))초 뒤 처리" }
        else if q?.spawnedAt != nil { text = "새 세션 준비 기다리는 중" }
        else if q != nil && st.session == "busy" { text = "세션 작업 끝나길 기다리는 중 (끝나면 후속까지 합쳐 넣음)" }
        else if q != nil { text = "다음 확인 때 처리" }
        let sessionLabel = ["idle": "쉬는 중", "busy": "일하는 중"][st.session] ?? "없음"
        let tickAgo = st.lastTickAt.flatMap { DateParsing.parseISO($0) }.map { "\(Int(now.timeIntervalSince($0)))초 전" } ?? "기록 없음"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle().fill(q == nil ? Color.green : Color.orange).frame(width: 6, height: 6)
                Text(text)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("세션 \(sessionLabel) · 모으는 시간 \(st.waitSec / 60)분 · 워커 확인 \(tickAgo)")
                .font(.system(size: 10))
                .foregroundColor(CraftTheme.textMuted)
            HStack(spacing: 6) {
                Button("지금 실행") { Task { await update(["action": "run_now", "roomName": room.safeName]) } }
                    .controlSize(.small)
                    .disabled(!inbox.admin || busy || noProject || st.running || !master)
                    .help("2분 대기를 건너뛰고 지금 세션에 넣는다 (세션이 일하는 중이면 끝난 뒤 넣는다)")
                Button("대기 취소") { Task { await update(["action": "cancel"]) } }
                    .controlSize(.small)
                    .disabled(!inbox.admin || busy || q == nil || st.running)
                Spacer()
            }
            if !actionNote.isEmpty {
                Text(actionNote)
                    .font(.system(size: 10))
                    .foregroundColor(.accentColor)
            }
            ForEach(st.log, id: \.self) { l in
                HStack(spacing: 5) {
                    Text(DateParsing.parseISO(l.at).map { Self.clock.string(from: $0) } ?? "")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(CraftTheme.textMuted)
                    Text(l.label)
                        .font(.system(size: 10))
                        .foregroundColor(l.outcome.hasPrefix("sent_") ? CraftTheme.textPrimary : (l.outcome == "already_replied" || l.outcome == "cancelled") ? CraftTheme.textMuted : .orange)
                        .lineLimit(1)
                        .help(l.detail)
                }
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(CraftTheme.textMuted.opacity(0.08)))
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    /// 화면 깜빡임 없이 조용히 다시 읽기 (실패해도 이전 상태 유지)
    private func refresh() async {
        let encoded = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
        if let data = try? await inbox.request("/api/auto-dispatch?chatId=\(encoded)"),
           let next = try? JSONDecoder().decode(AutoState.self, from: data) {
            state = next
        }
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
        note = ""; actionNote = ""
        let encoded = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
        do {
            state = try JSONDecoder().decode(AutoState.self, from: await inbox.request("/api/auto-dispatch?chatId=\(encoded)"))
        } catch {
            note = error.localizedDescription
        }
    }

    private func copyMappingPrompt() async {
        struct PromptResponse: Decodable { let prompt: String }
        let allowed = CharacterSet.alphanumerics
        let id = room.id.addingPercentEncoding(withAllowedCharacters: allowed) ?? room.id
        let name = room.safeName.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        do {
            let data = try await inbox.request("/api/project-mapping?chatId=\(id)&prompt=1&name=\(name)")
            let prompt = try JSONDecoder().decode(PromptResponse.self, from: data).prompt
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(prompt, forType: .string)
            mappingCopied = "✓ 복사됨"
        } catch {
            mappingCopied = "복사 실패"
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        mappingCopied = ""
    }

    private func update(_ patch: [String: Any]) async {
        busy = true
        defer { busy = false }
        var body = patch
        body["chatId"] = room.id
        do {
            let next = try JSONDecoder().decode(AutoState.self, from: await inbox.request("/api/auto-dispatch", body: body, timeout: 60))
            state = next
            note = ""
            if let r = next.actionResult { actionNote = r.message }
        } catch {
            note = error.localizedDescription
        }
    }
}
