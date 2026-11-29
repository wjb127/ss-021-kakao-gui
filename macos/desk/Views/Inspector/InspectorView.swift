import SwiftUI
import AppKit

enum InspectorTab: String, CaseIterable {
    case work = "업무"
    case reply = "답변"
    case link = "연동"
}

struct InspectorView: View {
    @ObservedObject var inbox: InboxStore
    let room: Room
    @Binding var selectedTab: InspectorTab

    // Work state
    @State private var work = ChatWork()
    @State private var people: [WorkPerson] = []
    @State private var ready = false
    @State private var dirty = false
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

    // Reply draft state
    @State private var replyTone = "casual"
    @State private var replyInstruction = ""
    @State private var replyDraft = ""
    @State private var replyLoading = false
    @State private var replyError = ""

    // Link / Project mapping state (NO Claude Code execution)
    @State private var paths: [String] = []
    @State private var newPath = ""
    @State private var pathNotice = ""
    @State private var suggestions: [ProjectSuggestion] = []
    @State private var suggesting = false

    var body: some View {
        VStack(spacing: 0) {
            // Segmented tabs
            HStack(spacing: 2) {
                ForEach(InspectorTab.allCases, id: \.self) { tab in
                    if tab == .work || inbox.admin {
                        Button {
                            selectedTab = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 11.5, weight: selectedTab == tab ? .semibold : .medium))
                                .foregroundColor(selectedTab == tab ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(
                                    selectedTab == tab ? CraftTheme.surfaceElevated : .clear,
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                                .shadow(color: selectedTab == tab ? Color.black.opacity(0.05) : .clear, radius: 1, y: 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(2)
            .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().overlay(CraftTheme.border)

            ScrollView {
                VStack(spacing: 12) {
                    switch selectedTab {
                    case .work:
                        workTab
                    case .reply:
                        replyTab
                    case .link:
                        linkTab
                    }
                }
                .padding(12)
            }
        }
        .background(CraftTheme.inspectorBg)
        .task(id: room.id) {
            await loadRoomInspector()
        }
    }

    // MARK: - Work Tab

    private var workTab: some View {
        VStack(spacing: 12) {
            // Stage & Meta Card
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("처리 단계")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Spacer()
                    if !workNotice.isEmpty {
                        Text(workNotice)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(CraftTheme.badgeGreenText)
                    } else if dirty {
                        Text("저장되지 않은 변경")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(CraftTheme.badgeAmberText)
                    }
                }

                Menu {
                    ForEach(Stage.allCases, id: \.self) { stage in
                        Button(stage.title) { Task { await inbox.move(room, to: stage) } }
                    }
                } label: {
                    HStack {
                        Circle().fill(room.stageEnum.accentColor).frame(width: 8, height: 8)
                        Text(room.stageEnum.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(CraftTheme.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10))
                            .foregroundColor(CraftTheme.textMuted)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(CraftTheme.border, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .disabled(!inbox.admin)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("담당자")
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.textMuted)
                        Picker("", selection: Binding(
                            get: { work.assigneeId },
                            set: { work.assigneeId = $0; dirty = true }
                        )) {
                            Text("미지정").tag("")
                            ForEach(people) { person in
                                Text(person.name).tag(person.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .disabled(!inbox.admin || !ready)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("대기 사항")
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.textMuted)
                        TextField("예: 호스팅 정보", text: Binding(
                            get: { work.waitingFor },
                            set: { work.waitingFor = $0; dirty = true }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(CraftTheme.border, lineWidth: 1))
                        .disabled(!inbox.admin || !ready)
                    }
                }

                dateFieldRow(title: "다음 응대일", value: Binding(
                    get: { work.nextContact },
                    set: { work.nextContact = $0; dirty = true }
                ))

                dateFieldRow(title: "작업 마감일", value: Binding(
                    get: { work.deadline },
                    set: { work.deadline = $0; dirty = true }
                ))

                if inbox.admin {
                    HStack {
                        Button(workBusy ? "저장 중…" : "업무 저장") {
                            Task { await saveWork() }
                        }
                        .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                        .disabled(!dirty || !ready || workBusy)

                        Spacer()

                        Button("새로고침") {
                            Task { await loadRoomInspector() }
                        }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                }
            }
            .craftCard()

            // Checklist Card
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("할 일 체크리스트")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Spacer()
                    let doneCount = work.items.filter(\.done).lengthCompat
                    Text("\(doneCount)/\(work.items.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(CraftTheme.textMuted)
                }

                if work.items.isEmpty {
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
                                        set: { item.done = $0; dirty = true }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)
                                    .disabled(!inbox.admin)

                                    Text(item.title)
                                        .font(.system(size: 12))
                                        .strikethrough(item.done)
                                        .foregroundColor(item.done ? CraftTheme.textMuted : CraftTheme.textPrimary)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    if inbox.admin {
                                        Button {
                                            work.items.removeAll { $0.id == item.id }
                                            dirty = true
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 10.5))
                                                .foregroundColor(CraftTheme.textMuted)
                                        }
                                        .buttonStyle(.plain)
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
                                                dirty = true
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
                            .disabled(newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .craftCard()

            // Customer Memo Card (1s auto-save)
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
                    .frame(minHeight: 82)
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
    }

    @ViewBuilder
    private func dateFieldRow(title: String, value: Binding<String>) -> some View {
        let parsedDate = parseDateString(value.wrappedValue)
        HStack {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(CraftTheme.textMuted)
            Spacer()
            if let date = parsedDate {
                DatePicker("", selection: Binding(
                    get: { date },
                    set: { value.wrappedValue = DateParsing.dayKeyFormatter.string(from: $0) }
                ), displayedComponents: .date)
                .labelsHidden()
                .disabled(!inbox.admin || !ready)

                if inbox.admin {
                    Button {
                        value.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 11))
                            .foregroundColor(CraftTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button("날짜 지정") {
                    value.wrappedValue = DateParsing.dayKeyFormatter.string(from: Date())
                }
                .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                .disabled(!inbox.admin || !ready)
            }
        }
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

    // MARK: - Reply Tab

    private var replyTab: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 9) {
                Text("답변 톤")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)

                HStack(spacing: 2) {
                    ForEach([("formal", "정중"), ("casual", "친근"), ("brief", "간결")], id: \.0) { toneKey, label in
                        Button {
                            replyTone = toneKey
                        } label: {
                            Text(label)
                                .font(.system(size: 11.5, weight: replyTone == toneKey ? .semibold : .medium))
                                .foregroundColor(replyTone == toneKey ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(replyTone == toneKey ? CraftTheme.surfaceElevated : .clear, in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 4) {
                    Text("추가 지시 (선택)")
                        .font(.system(size: 10.5))
                        .foregroundColor(CraftTheme.textMuted)
                    TextField("예: 내일 오전 11시까지 시안 공유 안내", text: $replyInstruction)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(CraftTheme.border, lineWidth: 1))
                }

                Button {
                    Task { await generateAIDraft() }
                } label: {
                    HStack {
                        if replyLoading { ProgressView().controlSize(.small) }
                        Text(replyLoading ? "생성 중…" : "✨ AI 답변 초안 생성")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(CraftPrimaryButtonStyle())
                .disabled(replyLoading)

                if !replyError.isEmpty {
                    Text(replyError)
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.badgeRed)
                }
            }
            .craftCard()

            if !replyDraft.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("생성된 초안")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    TextEditor(text: $replyDraft)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(minHeight: 120)
                        .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))

                    HStack(spacing: 6) {
                        Button("입력창에 넣기") {
                            inbox.composerInsertText = replyDraft
                            inbox.showToast("초안을 입력창에 넣었습니다")
                        }
                        .buttonStyle(CraftPrimaryButtonStyle(compact: true))

                        Button("복사") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(replyDraft, forType: .string)
                            inbox.showToast("답변 초안을 복사했습니다")
                        }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                }
                .craftCard()
            }
        }
    }

    // MARK: - Link Tab (Project Mapping + Context Export only)

    private var linkTab: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("연결된 로컬 프로젝트")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Spacer()
                    if !pathNotice.isEmpty {
                        Text(pathNotice)
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.badgeGreenText)
                    }
                }

                if paths.isEmpty {
                    Text("연결된 프로젝트 경로가 없습니다.")
                        .font(.system(size: 11.5))
                        .foregroundColor(CraftTheme.textMuted)
                } else {
                    ForEach(paths, id: \.self) { path in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(path)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 6))

                            HStack(spacing: 6) {
                                Button("컨텍스트 저장") {
                                    Task { await saveContext(to: path) }
                                }
                                .buttonStyle(CraftPrimaryButtonStyle(compact: true))

                                Button("연결 해제") {
                                    Task { await mutateMapping(path: path, method: "DELETE") }
                                }
                                .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("~/Project/...", text: $newPath)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(CraftTheme.border, lineWidth: 1))
                    Button("연결") {
                        Task { await mutateMapping(path: newPath, method: "POST") }
                    }
                    .buttonStyle(CraftPrimaryButtonStyle())
                    .disabled(newPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .craftCard()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("프로젝트 자동 추천")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Spacer()
                    Button(suggesting ? "스캔 중…" : "추천 스캔") {
                        Task { await fetchProjectSuggestions() }
                    }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    .disabled(suggesting)
                }

                ForEach(suggestions) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name)
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(Int(item.confidence * 100))% 일치")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(CraftTheme.badgeGreenText)
                        }
                        Text(item.reason)
                            .font(.system(size: 11))
                            .foregroundColor(CraftTheme.textSecondary)
                        Button("연결 추가") {
                            Task { await mutateMapping(path: item.projectPath, method: "POST") }
                        }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                    .padding(8)
                    .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                }
            }
            .craftCard()
        }
    }

    // MARK: - Helpers & API Calls

    private func loadRoomInspector() async {
        ready = false
        dirty = false
        workNotice = ""
        memoLoaded = false
        memoSavedLabel = ""
        pathNotice = ""
        suggestions = []
        replyError = ""
        replyDraft = ""
        do {
            let encoded = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
            async let workData = inbox.request("/api/work?chatId=\(encoded)")
            async let memoData = inbox.request("/api/memo?chatId=\(encoded)")
            async let pathData = inbox.request("/api/project-mapping?chatId=\(encoded)")

            let w = try JSONDecoder().decode(WorkResponse.self, from: await workData)
            struct MemoResp: Decodable { let content: String? }
            let m = try JSONDecoder().decode(MemoResp.self, from: await memoData)
            let p = try JSONDecoder().decode([String: [String]].self, from: await pathData)

            guard !Task.isCancelled else { return }
            work = w.work
            people = w.assignees ?? []
            ready = true
            memo = m.content ?? ""
            memoLoaded = true
            paths = p["paths"] ?? []
        } catch {
            if !Task.isCancelled { workNotice = error.localizedDescription }
        }
    }

    private func saveWork() async {
        workBusy = true
        defer { workBusy = false }
        do {
            var payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(work)) as! [String: Any]
            payload["items"] = work.items.map {
                ["id": $0.id, "title": $0.title, "done": $0.done, "sourceId": $0.sourceId as Any] as [String: Any]
            }
            let data = try await inbox.request("/api/work", body: ["chatId": room.id, "work": payload])
            let resp = try JSONDecoder().decode(WorkResponse.self, from: data)
            work = resp.work
            dirty = false
            workNotice = "저장됨"
        } catch {
            workNotice = error.localizedDescription
        }
    }

    private func addTodoItem() {
        let trimmed = newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        work.items.append(WorkItem(id: UUID().uuidString, title: trimmed, done: false, sourceId: nil))
        newItemTitle = ""
        dirty = true
    }

    private func assignSource(itemId: String, messageId: String) {
        if let idx = work.items.firstIndex(where: { $0.id == itemId }) {
            work.items[idx].sourceId = messageId
            dirty = true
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
                if !Task.isCancelled { memoSavedLabel = error.localizedDescription }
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

    private func generateAIDraft() async {
        replyLoading = true
        replyError = ""
        defer { replyLoading = false }
        do {
            var body: [String: Any] = ["chatId": room.id, "tone": replyTone]
            let inst = replyInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if !inst.isEmpty { body["instruction"] = inst }
            let data = try await inbox.request("/api/draft-reply", body: body, timeout: 60)
            struct DraftResp: Decodable { let draft: String }
            replyDraft = try JSONDecoder().decode(DraftResp.self, from: data).draft
        } catch {
            replyError = error.localizedDescription
        }
    }

    private func mutateMapping(path: String, method: String) async {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let data = try await inbox.request("/api/project-mapping", body: ["chatId": room.id, "projectPath": trimmed], method: method)
            paths = try JSONDecoder().decode([String: [String]].self, from: data)["paths"] ?? []
            if method == "POST" {
                newPath = ""
                suggestions.removeAll { $0.projectPath == trimmed }
            }
        } catch {
            pathNotice = error.localizedDescription
        }
    }

    private func saveContext(to path: String) async {
        do {
            _ = try await inbox.request("/api/save-context", body: ["chatId": room.id, "displayName": room.display_name, "projectPath": path])
            pathNotice = "KAKAO_CONTEXT.md 저장됨"
            inbox.showToast("KAKAO_CONTEXT.md를 저장했습니다")
        } catch {
            pathNotice = error.localizedDescription
        }
    }

    private func fetchProjectSuggestions() async {
        suggesting = true
        defer { suggesting = false }
        do {
            struct SuggestResp: Decodable { let suggestions: [ProjectSuggestion]? }
            let data = try await inbox.request("/api/suggest-projects", body: ["chatId": room.id, "displayName": room.display_name], timeout: 30)
            suggestions = try JSONDecoder().decode(SuggestResp.self, from: data).suggestions ?? []
        } catch {
            pathNotice = error.localizedDescription
        }
    }

    private func parseDateString(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        return DateParsing.dayKeyFormatter.date(from: value)
    }
}

private extension Array {
    var lengthCompat: Int { count }
}
