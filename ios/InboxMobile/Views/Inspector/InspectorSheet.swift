import SwiftUI

/// 대화창 '정보' 시트: 데스크 오른쪽 패널(InspectorView) — 자동 처리(고객 방만) · 할 일 체크리스트 · 고객 메모
struct InspectorSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let room: Room
    /// '원문 보기': 시트를 닫고 대화창에서 그 메시지로 이동
    let onJump: (String) -> Void

    // 할 일 (서버 메타 필드는 그대로 두고 체크리스트만 고친다)
    @State private var work = ChatWork()
    @State private var ready = false
    @State private var workBusy = false
    @State private var workNotice = ""
    @State private var newItemTitle = ""

    // 원문 연결 고르기
    @State private var sourceTarget: SourceTarget?

    // 메모
    @State private var memo = ""
    @State private var memoLoaded = false
    @StateObject private var memoSaver: MemoAutosaver

    init(room: Room, store: MobileStore, onJump: @escaping (String) -> Void) {
        self.room = room
        self.onJump = onJump
        _memoSaver = StateObject(wrappedValue: MemoAutosaver { chatId, text in
            try await store.saveMemo(chatId: chatId, content: text)
        })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    // 고객 방만: 자동 처리 / 자동배포 토글
                    if room.category == "client" {
                        AutoDispatchCard(room: room)
                    }
                    // 데스크 대화창 머리의 N일 복사 · 전체복사 (사용자 요청으로 이쪽에 모음)
                    CopyCard(room: room)
                    checklistCard
                    memoCard
                }
                .padding(12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(CraftTheme.inspectorBg)
            .navigationTitle(room.category == "client" ? "자동 처리 · 복사 · 할 일 · 메모" : "복사 · 할 일 · 메모")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await loadRoomInspector() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("할 일 · 메모 새로고침")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
            .task(id: room.id) { await loadRoomInspector() }
            .sheet(item: $sourceTarget) { target in
                SourcePickerSheet(room: room) { messageId in
                    assignSource(itemId: target.id, messageId: messageId)
                }
            }
        }
        // 시트 위에서도 저장 실패 같은 알림이 보이게
        .deskToastHost()
        // 닫을 때 마지막 입력을 버리지 않고 바로 저장한다
        .onDisappear { memoSaver.flush() }
    }

    // MARK: 할 일 체크리스트

    private var checklistCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("할 일 체크리스트")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
                Spacer()
                if !workNotice.isEmpty {
                    Text(workNotice)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(workNotice.contains("실패") || workNotice.contains("오류") ? CraftTheme.badgeRed : CraftTheme.badgeGreenText)
                }
                Text("\(work.items.filter(\.done).count)/\(work.items.count)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundColor(CraftTheme.textMuted)
            }

            if !ready {
                Text("불러오는 중…")
                    .font(.system(size: 13))
                    .foregroundColor(CraftTheme.textMuted)
                    .padding(.vertical, 4)
            } else if work.items.isEmpty {
                Text("등록된 할 일이 없어요.")
                    .font(.system(size: 13))
                    .foregroundColor(CraftTheme.textMuted)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach(work.items) { item in
                        itemRow(item)
                        Rectangle().fill(CraftTheme.border).frame(height: 1)
                    }
                }
            }

            if store.isAdmin {
                HStack(spacing: 6) {
                    TextField("+ 새 할 일 추가", text: $newItemTitle)
                        .font(.system(size: 14))
                        .submitLabel(.done)
                        .padding(.horizontal, 9)
                        .frame(height: 36)
                        .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                        .onSubmit { addTodoItem() }
                    Button("추가") { addTodoItem() }
                        .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                        .disabled(!ready || workBusy || newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .craftCard()
    }

    private func itemRow(_ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                // 데스크 체크박스. 관리자만 바꿀 수 있다
                Button {
                    setDone(item.id, !item.done)
                } label: {
                    Image(systemName: item.done ? "checkmark.square.fill" : "square")
                        .font(.system(size: 18))
                        .foregroundColor(item.done ? CraftTheme.accent : CraftTheme.textMuted)
                }
                .buttonStyle(.plain)
                .disabled(!store.isAdmin || workBusy)
                .accessibilityLabel(item.done ? "완료 취소" : "완료")

                Text(item.title)
                    .font(.system(size: 14))
                    .strikethrough(item.done)
                    .foregroundColor(item.done ? CraftTheme.textMuted : CraftTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if store.isAdmin {
                    Button {
                        work.items.removeAll { $0.id == item.id }
                        Task { await saveWork() }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                            .frame(width: 28, height: 24)
                    }
                    .buttonStyle(.plain)
                    .disabled(workBusy)
                    .accessibilityLabel("할 일 삭제")
                }
            }

            HStack(spacing: 12) {
                if let srcId = item.sourceId, !srcId.isEmpty {
                    Button("원문 보기 ↗") {
                        dismiss()
                        onJump(srcId)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.accent)
                }
                if store.isAdmin {
                    Button(item.sourceId == nil ? "원문 연결" : "변경") {
                        sourceTarget = SourceTarget(id: item.id)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textSecondary)
                    .disabled(!ready || workBusy)
                    if item.sourceId != nil {
                        Button("해제") {
                            guard ready, !workBusy else { return }
                            if let idx = work.items.firstIndex(where: { $0.id == item.id }) {
                                work.items[idx].sourceId = nil
                                Task { await saveWork() }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundColor(CraftTheme.textMuted)
                        .disabled(!ready || workBusy)
                    }
                }
            }
            .padding(.leading, 26)
        }
        .padding(.vertical, 8)
    }

    // MARK: 고객 메모

    private var memoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("고객 메모")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
                Spacer()
                Text(memoSaver.label.isEmpty ? "1초 자동저장" : memoSaver.label)
                    .font(.system(size: 11.5))
                    .foregroundColor(memoSaver.label == "저장됨" ? CraftTheme.badgeGreenText : CraftTheme.textMuted)
            }
            TextEditor(text: $memo)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 180)
                .background(CraftTheme.chatBg, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                .disabled(!memoLoaded || !store.isAdmin)
                .onChange(of: memo) { _, value in
                    guard memoLoaded, store.isAdmin else { return }
                    memoSaver.changed(chatId: room.id, text: value)
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .craftCard()
    }

    // MARK: 불러오기 · 저장 (데스크 loadRoomInspector · saveWork · addTodoItem · assignSource)

    private func loadRoomInspector() async {
        ready = false
        workNotice = ""
        // 새로고침이어도 편집칸은 그대로 둔다 (입력 중인 글을 서버 값으로 덮지 않음)
        async let workResp = store.loadWork(chatId: room.id)
        var failed = false
        do {
            let w = try await workResp
            if !Task.isCancelled {
                work = w.work
                ready = true
            }
        } catch {
            failed = true
        }
        do {
            // 대기 중인 메모 저장을 끝까지 기다린 뒤 받은 값. nil 이면(저장 실패·그사이 입력) 편집칸을 덮지 않는다
            let m = try await memoSaver.reload(current: { memo }) {
                try await store.loadMemo(chatId: room.id)
            }
            if let m, !Task.isCancelled {
                // reload 가 이 값을 불러온 값으로 기억해서 아래 대입으로 생기는 onChange 는 저장하지 않는다
                memo = m
                memoLoaded = true
            }
        } catch {
            failed = true
        }
        if failed && !Task.isCancelled { workNotice = "불러오기 실패" }
    }

    private func saveWork() async {
        guard ready else { return }
        workBusy = true
        workNotice = "저장 중…"
        defer { workBusy = false }
        do {
            work = try await store.saveWork(chatId: room.id, work: work)
            workNotice = "저장됨"
        } catch {
            // 다른 변경(409)이면 서버 문구가 그대로 보인다. 새로고침으로 최신을 받는다 (데스크와 같음)
            workNotice = "저장 실패"
            store.showToast(error.localizedDescription, style: .error)
        }
    }

    private func setDone(_ id: String, _ done: Bool) {
        guard let idx = work.items.firstIndex(where: { $0.id == id }) else { return }
        work.items[idx].done = done
        Task { await saveWork() }
    }

    private func addTodoItem() {
        let trimmed = newItemTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, ready, !workBusy else { return }
        work.items.append(WorkItem(id: UUID().uuidString, title: trimmed, done: false, sourceId: nil))
        newItemTitle = ""
        Task { await saveWork() }
    }

    private func assignSource(itemId: String, messageId: String) {
        // 저장 중에 고른 연결은 저장 결과가 덮으므로 받지 않는다
        guard ready, !workBusy else { sourceTarget = nil; return }
        if let idx = work.items.firstIndex(where: { $0.id == itemId }) {
            work.items[idx].sourceId = messageId
            Task { await saveWork() }
        }
        sourceTarget = nil
    }
}

private struct SourceTarget: Identifiable {
    let id: String
}

/// 원문 메시지 연결: 검색하거나(이 방 메시지) 비워 두면 최근 대화 30개에서 고른다 (데스크 sourcePickerPopover)
private struct SourcePickerSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let room: Room
    let onPick: (String) -> Void

    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    TextField("메시지 검색… (비워두면 최근 대화)", text: $query)
                        .font(.system(size: 14))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .padding(.horizontal, 9)
                        .frame(height: 36)
                        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                        .onSubmit { Task { await runSearch() } }
                    Button("검색") { Task { await runSearch() } }
                        .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if searching {
                            ProgressView().controlSize(.small)
                        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ForEach(hits) { hit in
                                pickRow(
                                    id: hit.id,
                                    meta: String(hit.timestamp.prefix(16).replacingOccurrences(of: "T", with: " ")),
                                    text: hit.snippet.isEmpty ? hit.text : hit.snippet
                                )
                            }
                        } else {
                            ForEach(recent) { entry in
                                pickRow(
                                    id: entry.id,
                                    meta: "\(entry.senderDisplay) · \(entry.date.map { DateText.minuteKey.string(from: $0) } ?? String(entry.timestamp.prefix(16)))",
                                    text: entry.text.isEmpty ? "[\(entry.mediaLabel)]" : entry.text
                                )
                            }
                        }
                    }
                }
            }
            .padding(12)
            .background(CraftTheme.windowBg)
            .navigationTitle("원문 메시지 연결")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("닫기") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    /// 대화창에 불러온 최근 30개 (최신 먼저)
    private var recent: [Entry] {
        store.currentRoomID == room.id ? Array(store.entries.suffix(30).reversed()) : []
    }

    private func pickRow(id: String, meta: String, text: String) -> some View {
        Button {
            onPick(id)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(meta)
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.textMuted)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { hits = []; return }
        searching = true
        defer { searching = false }
        if let found = try? await store.searchMessages(chatId: room.id, query: q) { hits = found }
    }
}
