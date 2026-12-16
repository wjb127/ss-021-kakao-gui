import SwiftUI
import AppKit
import UniformTypeIdentifiers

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
    @State private var loadedMemo = ""

    // 연결된 프로젝트 · 팝업
    @State private var projectPaths: [String] = []
    @State private var projectsLoaded = false
    @State private var projectBusy = false
    @State private var projectNotice = ""
    @State private var draggingPath: String?
    @State private var pendingRemovePath: String?
    @State private var showTodoSheet = false
    @State private var showMemoSheet = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("프로젝트 · 할 일 · 메모")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
                Spacer()
                Button {
                    Task { await loadRoomInspector() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(CraftIconButtonStyle())
                .help("새로고침")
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
                    projectsCard
                    workButtons
                }
                .padding(12)
            }
        }
        .background(CraftTheme.inspectorBg)
        .task(id: room.id) {
            showTodoSheet = false
            showMemoSheet = false
            await loadRoomInspector()
        }
        .onChange(of: memo) { value in
            // 불러온 값 그대로면 저장하지 않는다 (방을 열기만 해도 저장되던 것 방지)
            guard memoLoaded, inbox.admin, value != loadedMemo else { return }
            scheduleMemoSave(value)
        }
        .sheet(isPresented: $showTodoSheet) {
            popupFrame(title: "할 일 체크리스트", width: 440, height: 540, close: { showTodoSheet = false }) {
                ScrollView { checklistContent.padding(14) }
            }
        }
        .sheet(isPresented: $showMemoSheet) {
            popupFrame(title: "고객 메모", width: 480, height: 500, close: { showMemoSheet = false }) {
                memoContent.padding(14)
            }
        }
    }

    // MARK: - 연결된 프로젝트

    private var projectsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("연결된 프로젝트")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
                if projectPaths.count > 1 && inbox.admin {
                    Text("끌어서 순서 변경")
                        .font(.system(size: 10))
                        .foregroundColor(CraftTheme.textMuted)
                }
                Spacer()
                if inbox.admin {
                    Button {
                        pickProjectFolder()
                    } label: {
                        Label("추가", systemImage: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(CraftTheme.accent)
                    .disabled(!projectsLoaded || projectBusy)
                    .help("프로젝트 폴더를 골라 이 방에 연결")
                }
            }
            if !projectsLoaded {
                Text("불러오는 중…")
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textMuted)
            } else if projectPaths.isEmpty {
                Text("연결된 프로젝트가 없어요.")
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textMuted)
            } else {
                ForEach(Array(projectPaths.enumerated()), id: \.element) { index, path in
                    projectRow(path, index: index)
                        .onDrag {
                            draggingPath = path
                            return NSItemProvider(object: path as NSString)
                        }
                        .onDrop(of: [.text], delegate: ProjectDropDelegate(
                            target: path,
                            paths: $projectPaths,
                            dragging: $draggingPath,
                            enabled: inbox.admin && !projectBusy,
                            commit: { Task { await saveProjectOrder() } }
                        ))
                }
            }
            if !projectNotice.isEmpty {
                Text(projectNotice)
                    .font(.system(size: 10.5))
                    .foregroundColor(CraftTheme.badgeRed)
            }
        }
        .craftCard()
        // 줄 사이 빈틈이나 카드 안 다른 곳에 놓아도 바뀐 순서를 저장한다
        .onDrop(of: [.text], isTargeted: nil) { _ in
            guard draggingPath != nil else { return false }
            draggingPath = nil
            Task { await saveProjectOrder() }
            return true
        }
        .confirmationDialog(
            "프로젝트 연결을 끊을까요?",
            isPresented: Binding(get: { pendingRemovePath != nil }, set: { if !$0 { pendingRemovePath = nil } }),
            titleVisibility: .visible,
            presenting: pendingRemovePath
        ) { path in
            Button("연결 끊기", role: .destructive) { Task { await removeProject(path) } }
            Button("취소", role: .cancel) {}
        } message: { path in
            Text("\((path as NSString).lastPathComponent) 폴더는 그대로 두고 이 방과의 연결만 끊어요.")
        }
    }

    private func projectRow(_ path: String, index: Int) -> some View {
        let expanded = (path as NSString).expandingTildeInPath
        let home = NSHomeDirectory()
        let shown = expanded.hasPrefix(home) ? "~" + expanded.dropFirst(home.count) : expanded
        let first = index == 0
        let dragged = draggingPath == path
        return HStack(spacing: 6) {
            if inbox.admin && projectPaths.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10))
                    .foregroundColor(CraftTheme.textMuted)
                    .help("끌어서 순서 바꾸기")
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(first ? "1순위 · 자동 실행" : "\(index + 1)순위")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(first ? .white : CraftTheme.textSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(first ? CraftTheme.accent : CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 4))
                        .help(first ? "자동 처리는 이 프로젝트 세션에 들어간다. 다른 프로젝트 요청은 /km 으로 넘긴다" : "관련 프로젝트")
                    Text((expanded as NSString).lastPathComponent)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(CraftTheme.textPrimary)
                        .lineLimit(1)
                }
                Text(shown)
                    .font(.system(size: 10))
                    .foregroundColor(CraftTheme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(expanded)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(expanded, forType: .string)
                inbox.showToast("경로를 복사했어요", style: .success)
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 10.5))
            }
            .buttonStyle(.plain)
            .foregroundColor(CraftTheme.textMuted)
            .help("경로 복사")
            Button {
                if FileManager.default.fileExists(atPath: expanded) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded)])
                } else {
                    inbox.showToast("폴더를 찾을 수 없어요", style: .error)
                }
            } label: {
                Image(systemName: "arrow.up.forward.app").font(.system(size: 10.5))
            }
            .buttonStyle(.plain)
            .foregroundColor(CraftTheme.textMuted)
            .help("Finder 에서 보기")
            if inbox.admin {
                Button {
                    pendingRemovePath = path
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundColor(CraftTheme.textMuted)
                .disabled(projectBusy)
                .help("연결 끊기")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(first ? CraftTheme.accent.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(first ? CraftTheme.accent.opacity(0.35) : CraftTheme.border, lineWidth: 1))
        .opacity(dragged ? 0.5 : 1)
        .contentShape(Rectangle())
    }

    private func pickProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "연결"
        panel.message = "이 방에 연결할 프로젝트 폴더를 고르세요"
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Project")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await addProject(url.path) }
    }

    private struct PathsResp: Decodable { let paths: [String] }

    private func addProject(_ path: String) async {
        projectBusy = true
        defer { projectBusy = false }
        do {
            let data = try await inbox.request("/api/project-mapping", body: ["chatId": room.id, "projectPath": path])
            projectPaths = try JSONDecoder().decode(PathsResp.self, from: data).paths
            projectNotice = ""
        } catch {
            projectNotice = "추가 실패: \(error.localizedDescription)"
        }
    }

    private func removeProject(_ path: String) async {
        projectBusy = true
        defer { projectBusy = false }
        do {
            let data = try await inbox.request("/api/project-mapping", body: ["chatId": room.id, "projectPath": path], method: "DELETE")
            projectPaths = try JSONDecoder().decode(PathsResp.self, from: data).paths
            projectNotice = ""
        } catch {
            projectNotice = "연결 끊기 실패: \(error.localizedDescription)"
        }
    }

    private func saveProjectOrder() async {
        let order = projectPaths
        projectBusy = true
        defer { projectBusy = false }
        do {
            let data = try await inbox.request("/api/project-mapping", body: ["chatId": room.id, "paths": order], method: "PUT")
            projectPaths = try JSONDecoder().decode(PathsResp.self, from: data).paths
            projectNotice = ""
            if projectPaths.first != nil, order.first != nil {
                inbox.showToast("1순위: \((projectPaths[0] as NSString).lastPathComponent)", style: .success)
            }
        } catch {
            projectNotice = "순서 저장 실패: \(error.localizedDescription)"
            await reloadProjects()
        }
    }

    private func reloadProjects() async {
        let pathId = room.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room.id
        if let data = try? await inbox.request("/api/project-mapping?chatId=\(pathId)"),
           let resp = try? JSONDecoder().decode(PathsResp.self, from: data) {
            projectPaths = resp.paths
        }
    }

    // MARK: - 할 일 · 메모 버튼 (누르면 창으로 연다)

    private var workButtons: some View {
        let doneCount = work.items.filter(\.done).count
        let memoFirstLine = memo.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return HStack(spacing: 8) {
            compactButton(
                icon: "checklist",
                title: "할 일",
                detail: !ready ? "…" : work.items.isEmpty ? "없음" : "\(doneCount)/\(work.items.count)"
            ) { showTodoSheet = true }
            compactButton(
                icon: "note.text",
                title: "메모",
                detail: !memoLoaded ? "…" : memoFirstLine.isEmpty ? "비어 있음" : memoFirstLine
            ) { showMemoSheet = true }
        }
    }

    private func compactButton(icon: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.accent)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                Text(detail)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(CraftTheme.textMuted)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func popupFrame<Content: View>(title: String, width: CGFloat, height: CGFloat, close: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
                Text(room.safeName)
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.textMuted)
                    .lineLimit(1)
                Spacer()
                Button("닫기", action: close)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider().overlay(CraftTheme.border)
            content()
        }
        .frame(width: width, height: height)
        .background(CraftTheme.inspectorBg)
    }

    // MARK: - Checklist

    private var checklistContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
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
    }

    // MARK: - Memo

    private var memoContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Text(memoSavedLabel.isEmpty ? "1초 자동저장" : memoSavedLabel)
                    .font(.system(size: 10.5))
                    .foregroundColor(memoSavedLabel == "저장됨" ? CraftTheme.badgeGreenText : CraftTheme.textMuted)
            }

            TextEditor(text: $memo)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                .disabled(!memoLoaded || !inbox.admin)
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

    // MARK: - API Calls

    private func loadRoomInspector() async {
        ready = false
        workNotice = ""
        memoLoaded = false
        memoSavedLabel = ""
        projectsLoaded = false
        projectNotice = ""
        let pathId = room.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room.id
        async let pathsData = try? inbox.request("/api/project-mapping?chatId=\(pathId)")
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
            loadedMemo = m.content ?? ""
            memo = loadedMemo
            memoLoaded = true
        } catch {
            if !Task.isCancelled { workNotice = "불러오기 실패" }
        }
        // 프로젝트 목록은 할 일·메모 실패와 상관없이 채운다 (방을 바꿔 취소됐으면 건너뜀)
        let paths = await pathsData.flatMap { try? JSONDecoder().decode(PathsResp.self, from: $0) }?.paths
        guard !Task.isCancelled else { return }
        projectPaths = paths ?? []
        projectsLoaded = true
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
                if !Task.isCancelled {
                    memoSavedLabel = "저장됨"
                    if roomId == room.id { loadedMemo = text }
                }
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

/// 연결 프로젝트 줄을 끌어 놓으면 위치를 바로 바꾸고, 놓는 순간 서버에 순서를 저장한다
private struct ProjectDropDelegate: DropDelegate {
    let target: String
    @Binding var paths: [String]
    @Binding var dragging: String?
    let enabled: Bool
    let commit: () -> Void

    func validateDrop(info: DropInfo) -> Bool { enabled && dragging != nil }

    func dropEntered(info: DropInfo) {
        guard enabled, let dragging, dragging != target,
              let from = paths.firstIndex(of: dragging),
              let to = paths.firstIndex(of: target) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            paths.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard enabled, dragging != nil else { return false }
        dragging = nil
        commit()
        return true
    }
}
