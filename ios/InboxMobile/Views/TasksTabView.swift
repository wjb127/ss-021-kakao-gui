import SwiftUI

/// 할 일 탭 (데스크 TasksView): 대화방별 응대일 · 마감일 · 체크리스트 통합. 누르면 그 방 대화창
struct TasksTabView: View {
    @EnvironmentObject var store: MobileStore
    /// 설정에서 단계 색을 바꾸면 바로 다시 그린다
    @ObservedObject private var stageColors = StageColors.shared
    @State private var today = ""
    @State private var tasks: [TaskAgendaItem] = []
    @State private var loading = false
    @State private var error = ""
    @State private var filterMode: TaskFilter = .all

    private var filtered: [TaskAgendaItem] { TaskAgenda.filter(tasks, mode: filterMode, userId: store.user?.id) }

    var body: some View {
        let items = filtered
        let due = items.filter { TaskAgenda.isDue($0, today: today) }
        let upcoming = items.filter { !TaskAgenda.isDue($0, today: today) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("오늘 할 일 모아보기")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(CraftTheme.textPrimary)
                        Text(today.isEmpty ? "대화방별 응대일 · 마감일 · 체크리스트 통합" : "\(today) 기준 · 대화방별 응대일 · 마감일 · 체크리스트 통합")
                            .font(.system(size: 12))
                            .foregroundColor(CraftTheme.textSecondary)
                    }
                    filterBar

                    if loading && tasks.isEmpty {
                        ProgressView("할 일을 불러오는 중…")
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else if !error.isEmpty {
                        Text(error).foregroundColor(CraftTheme.badgeRed)
                    } else if items.isEmpty {
                        Text("표시할 할 일이 없습니다.")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        if !due.isEmpty { taskGroup(title: "🔴 오늘 / 지연됨", items: due) }
                        if !upcoming.isEmpty { taskGroup(title: "📅 예정 및 일반 할 일", items: upcoming) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .refreshable { await loadTasks() }
            .background(CraftTheme.windowBg)
            .navigationTitle("할 일")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("새로고침") { Task { await loadTasks() } }
                }
            }
            .task { await loadTasks() }
        }
    }

    /// 전체 · 내 담당 · 지연/오늘 (데스크 세그먼트와 같은 글자)
    private var filterBar: some View {
        HStack(spacing: 2) {
            ForEach([(TaskFilter.all, "전체 (\(tasks.count))"), (.mine, "내 담당"), (.overdue, "지연/오늘")], id: \.0) { key, label in
                let on = filterMode == key
                Button {
                    filterMode = key
                } label: {
                    Text(label)
                        .font(.system(size: 13, weight: on ? .semibold : .medium))
                        .foregroundColor(on ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(on ? CraftTheme.surfaceElevated : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .shadow(color: on ? CraftTheme.cardShadow : .clear, radius: 1, y: 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
    }

    private func taskGroup(title: String, items: [TaskAgendaItem]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
                Spacer()
                Text("\(items.count)건")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(CraftTheme.surfaceMuted)

            Rectangle().fill(CraftTheme.border).frame(height: 1)

            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                Button {
                    Task { await store.openRoom(item.chatId) }
                } label: {
                    taskRow(item)
                }
                .buttonStyle(.plain)
                if idx < items.count - 1 {
                    Rectangle().fill(CraftTheme.border).frame(height: 1)
                }
            }
        }
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.border, lineWidth: 1))
    }

    private func taskRow(_ item: TaskAgendaItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.chatName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1)
                Text(item.title)
                    .font(.system(size: 13))
                    .foregroundColor(CraftTheme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(item.assigneeName)
                    if !item.date.isEmpty { Text("· \(item.date)") }
                }
                .font(.system(size: 11.5))
                .foregroundColor(CraftTheme.textMuted)
            }
            Spacer(minLength: 6)
            let stage = Stage(rawValue: item.stage) ?? .new
            let color = CraftTheme.stageColor(stage)
            Text(stage.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(color)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(CraftTheme.textMuted)
                .accessibilityLabel("대화 열기")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func loadTasks() async {
        loading = true
        error = ""
        defer { loading = false }
        do {
            let resp = try await store.loadTasks()
            today = resp.today
            tasks = resp.tasks
        } catch {
            self.error = error.localizedDescription
        }
    }
}
