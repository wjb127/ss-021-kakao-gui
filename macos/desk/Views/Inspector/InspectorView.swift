import SwiftUI
import AppKit

struct InspectorView: View {
    @ObservedObject var inbox: InboxStore
    let room: Room

    // Work state (preserves server metadata fields, edits checklist only)
    @State private var work = ChatWork()
    @State private var ready = false
    @State private var workBusy = false
    @State private var workNotice = ""
    @State private var newItemTitle = ""

    // Source link picker popover
    @State private var sourceTargetId: String?
    @State private var sourceQuery = ""
    @State private var sourceHits: [SearchHit] = []
    @State private var sourceSearching = false

    // Memo state
    @State private var memo = ""
    @State private var memoLoaded = false
    @State private var memoSavedLabel = ""
    @State private var memoTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("할 일 · 메모")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
                Spacer()
                Button {
                    Task { await loadRoomInspector() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(CraftIconButtonStyle())
                .help("할 일 · 메모 새로고침")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().overlay(CraftTheme.border)

            ScrollView {
                VStack(spacing: 12) {
                    // 고객 방만: 자동 처리 / 자동배포 토글
                    if room.category == "client" {
                        AutoDispatchCard(inbox: inbox, room: room)
                    }
                    checklistCard
                    memoCard
                }
                .padding(12)
            }
        }
        .background(CraftTheme.inspectorBg)
        .task(id: room.id) {
            await loadRoomInspector()
        }
    }

    // MARK: - Checklist Card

    private var checklistCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("할 일 체크리스트")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
                Spacer()
                if !workNotice.isEmpty {
                    Text(workNotice)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(workNotice.contains("실패") || workNotice.contains("오류") ? CraftTheme.badgeRed : CraftTheme.badgeGreenText)
                }
                let doneCount = work.items.filter(\.done).count
                Text("\(doneCount)/\(work.items.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(CraftTheme.textMuted)
            }

            if !ready {
                Text("불러오는 중…")
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textMuted)
                    .padding(.vertical, 4)
            } else if work.items.isEmpty {
                Text("등록된 할 일이 없어요.")
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textMuted)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach($work.items) { $item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top, spacing: 7) {
                                Toggle("", isOn: Binding(
                                    get: { item.done },
                                    set: { newValue in
                                        item.done = newValue
                                        Task { await saveWork() }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                .disabled(!inbox.admin || workBusy)

                                Text(item.title)
                                    .font(.system(size: 12))
                                    .strikethrough(item.done)
                                    .foregroundColor(item.done ? CraftTheme.textMuted : CraftTheme.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if inbox.admin {
                                    Button {
                                        work.items.removeAll { $0.id == item.id }
                                        Task { await saveWork() }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(CraftTheme.textMuted)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(workBusy)
                                }
                            }

                            HStack(spacing: 8) {
                                if let srcId = item.sourceId, !srcId.isEmpty {
                                    Button("원문 보기 ↗") {
                                        let nonce = (inbox.jumpTarget?.nonce ?? 0) + 1
                                        inbox.jumpTarget = (room.id, srcId, nonce)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(CraftTheme.accent)
                                }
                                if inbox.admin {
                                    Button(item.sourceId == nil ? "원문 연결" : "변경") {
                                        sourceTargetId = item.id
                                        sourceQuery = ""
                                        sourceHits = []
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(CraftTheme.textSecondary)
                                    .popover(isPresented: Binding(
                                        get: { sourceTargetId == item.id },
                                        set: { if !$0 { sourceTargetId = nil } }
                                    )) {
                                        sourcePickerPopover(for: item.id)
                                    }
                                    if item.sourceId != nil {
                                        Button("해제") {
                                            item.sourceId = nil
                                            Task { await saveWork() }
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 10.5))
                                        .foregroundColor(CraftTheme.textMuted)
                                    }
                                }
                            }
                            .padding(.leading, 22)
                        }
                        .padding(.vertical, 6)
                        Divider().overlay(CraftTheme.border)
                    }
                }
            }

            if inbox.admin {
                HStack(spacing: 6) {
                    TextField("+ 새 할 일 추가", text: $newItemTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(CraftTheme.border, lineWidth: 1))
                        .onSubmit { addTodoItem() }

                    Button("추가") { addTodoItem() }
                        .buttonStyle(CraftPrimaryButtonStyle())
                        .disabled(!ready || workBusy || newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .craftCard()
    }

    // MARK: - Memo Card

    private var memoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("고객 메모")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
                Spacer()
                Text(memoSavedLabel.isEmpty ? "1초 자동저장" : memoSavedLabel)
                    .font(.system(size: 10.5))
                    .foregroundColor(memoSavedLabel == "저장됨" ? CraftTheme.badgeGreenText : CraftTheme.textMuted)
            }

            TextEditor(text: $memo)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 180)
                .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                .disabled(!memoLoaded || !inbox.admin)
                .onChange(of: memo) { value in
                    guard memoLoaded, inbox.admin else { return }
                    scheduleMemoSave(value)
                }
        }
        .craftCard()
    }

    private func sourcePickerPopover(for itemId: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("원문 메시지 연결")
                .font(.system(size: 12, weight: .bold))
            HStack(spacing: 6) {
                TextField("메시지 검색… (비워두면 최근 대화)", text: $sourceQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await runSourceSearch() } }
                Button("검색") { Task { await runSourceSearch() } }
                    .buttonStyle(CraftPrimaryButtonStyle(compact: true))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if sourceSearching {
                        ProgressView().controlSize(.small)
                    } else if !sourceQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ForEach(sourceHits) { hit in
                            Button {
                                assignSource(itemId: itemId, messageId: hit.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(hit.timestamp.prefix(16).replacingOccurrences(of: "T", with: " ")))
                                        .font(.system(size: 10))
                                        .foregroundColor(CraftTheme.textMuted)
                                    Text(hit.snippet.isEmpty ? hit.text : hit.snippet)
                                        .font(.system(size: 11.5))
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        ForEach(inbox.entries.suffix(30).reversed()) { entry in
                            Button {
                                assignSource(itemId: itemId, messageId: entry.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(entry.senderDisplay) · \(entry.displayTime)")
                                        .font(.system(size: 10))
                                        .foregroundColor(CraftTheme.textMuted)
                                    Text(entry.text.isEmpty ? "[\(entry.mediaLabel)]" : entry.text)
                                        .font(.system(size: 11.5))
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(height: 240)
        }
        .padding(12)
        .frame(width: 320)
    }

    // MARK: - API Calls

    private func loadRoomInspector() async {
        ready = false
        workNotice = ""
        memoLoaded = false
        memoSavedLabel = ""
        do {
            let encoded = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
            async let workData = inbox.request("/api/work?chatId=\(encoded)")
            async let memoData = inbox.request("/api/memo?chatId=\(encoded)")

            let w = try JSONDecoder().decode(WorkResponse.self, from: await workData)
            struct MemoResp: Decodable { let content: String? }
            let m = try JSONDecoder().decode(MemoResp.self, from: await memoData)

            guard !Task.isCancelled else { return }
            work = w.work
            ready = true
            memo = m.content ?? ""
            memoLoaded = true
        } catch {
            if !Task.isCancelled { workNotice = "불러오기 실패" }
        }
    }

    private func saveWork() async {
        guard ready else { return }
        workBusy = true
        workNotice = "저장 중…"
        defer { workBusy = false }
        do {
            var payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(work)) as! [String: Any]
            payload["items"] = work.items.map {
                ["id": $0.id, "title": $0.title, "done": $0.done, "sourceId": $0.sourceId as Any] as [String: Any]
            }
            let data = try await inbox.request("/api/work", body: ["chatId": room.id, "work": payload])
            let resp = try JSONDecoder().decode(WorkResponse.self, from: data)
            work = resp.work
            workNotice = "저장됨"
        } catch {
            workNotice = "저장 실패"
            inbox.showToast(error.localizedDescription, style: .error)
        }
    }

    private func addTodoItem() {
        let trimmed = newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, ready, !workBusy else { return }
        work.items.append(WorkItem(id: UUID().uuidString, title: trimmed, done: false, sourceId: nil))
        newItemTitle = ""
        Task { await saveWork() }
    }

    private func assignSource(itemId: String, messageId: String) {
        if let idx = work.items.firstIndex(where: { $0.id == itemId }) {
            work.items[idx].sourceId = messageId
            Task { await saveWork() }
        }
        sourceTargetId = nil
    }

    private func scheduleMemoSave(_ text: String) {
        memoTask?.cancel()
        memoSavedLabel = "저장 대기…"
        let roomId = room.id
        memoTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            do {
                _ = try await inbox.request("/api/memo", body: ["chatId": roomId, "content": text])
                if !Task.isCancelled { memoSavedLabel = "저장됨" }
            } catch {
                if !Task.isCancelled { memoSavedLabel = "저장 실패" }
            }
        }
    }

    private func runSourceSearch() async {
        let q = sourceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { sourceHits = []; return }
        sourceSearching = true
        defer { sourceSearching = false }
        var comp = URLComponents()
        comp.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "chatId", value: room.id)]
        if let data = try? await inbox.request("/api/search?\(comp.percentEncodedQuery ?? "")"),
           let resp = try? JSONDecoder().decode(SearchResponse.self, from: data) {
            sourceHits = resp.messages
        }
    }
}
