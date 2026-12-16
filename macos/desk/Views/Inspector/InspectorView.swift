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
    @State private var loadedMemo = ""

    // 연결된 프로젝트 · 팝업
    @State private var projectPaths: [String] = []
    @State private var projectsLoaded = false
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
                Spacer()
                if projectsLoaded {
                    Text("\(projectPaths.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(CraftTheme.textMuted)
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
                ForEach(projectPaths, id: \.self) { path in
                    projectRow(path)
                }
            }
        }
        .craftCard()
    }

    private func projectRow(_ path: String) -> some View {
        let expanded = (path as NSString).expandingTildeInPath
        let home = NSHomeDirectory()
        let shown = expanded.hasPrefix(home) ? "~" + expanded.dropFirst(home.count) : expanded
        return HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 11))
                .foregroundColor(CraftTheme.textSecondary)
            VStack(alignment: .leading, spacing: 1) {
                Text((expanded as NSString).lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1)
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
                let url = URL(fileURLWithPath: expanded)
                if FileManager.default.fileExists(atPath: expanded) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    inbox.showToast("폴더를 찾을 수 없어요", style: .error)
                }
            } label: {
                Image(systemName: "arrow.up.forward.app").font(.system(size: 10.5))
            }
            .buttonStyle(.plain)
            .foregroundColor(CraftTheme.textMuted)
            .help("Finder 에서 보기")
        }
        .padding(.vertical, 2)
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
        struct PathsResp: Decodable { let paths: [String] }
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
