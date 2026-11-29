import SwiftUI

struct TasksView: View {
    @ObservedObject var inbox: InboxStore
    @ObservedObject private var stageColors = StageColors.shared
    @State private var today = ""
    @State private var tasks: [TaskAgendaItem] = []
    @State private var loading = false
    @State private var error = ""
    @State private var filterMode = "all"

    private var filteredTasks: [TaskAgendaItem] {
        switch filterMode {
        case "mine":
            let uid = inbox.currentUser?.id ?? ""
            return tasks.filter { $0.assigneeId == uid }
        case "overdue":
            return tasks.filter { $0.overdue == true }
        default:
            return tasks
        }
    }

    private var overdueTasks: [TaskAgendaItem] {
        filteredTasks.filter { $0.overdue == true || (!today.isEmpty && !$0.date.isEmpty && $0.date <= today) }
    }

    private var upcomingTasks: [TaskAgendaItem] {
        filteredTasks.filter { !($0.overdue == true || (!today.isEmpty && !$0.date.isEmpty && $0.date <= today)) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("오늘 할 일 모아보기")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(CraftTheme.textPrimary)
                        Text(today.isEmpty ? "대화방별 응대일 · 마감일 · 체크리스트 통합" : "\(today) 기준 · 대화방별 응대일 · 마감일 · 체크리스트 통합")
                            .font(.system(size: 12))
                            .foregroundColor(CraftTheme.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 2) {
                        ForEach([("all", "전체 (\(tasks.count))"), ("mine", "내 담당"), ("overdue", "지연/오늘")], id: \.0) { key, label in
                            Button {
                                filterMode = key
                            } label: {
                                Text(label)
                                    .font(.system(size: 11.5, weight: filterMode == key ? .semibold : .medium))
                                    .foregroundColor(filterMode == key ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 24)
                                    .background(filterMode == key ? CraftTheme.surfaceElevated : .clear, in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 7))

                    Button("새로고침") {
                        Task { await loadTasks() }
                    }
                    .buttonStyle(CraftSecondaryButtonStyle())
                }

                if loading && tasks.isEmpty {
                    ProgressView("할 일을 불러오는 중…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if !error.isEmpty {
                    Text(error).foregroundColor(CraftTheme.badgeRed)
                } else if filteredTasks.isEmpty {
                    Text("표시할 할 일이 없습니다.")
                        .font(.system(size: 13))
                        .foregroundColor(CraftTheme.textMuted)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    if !overdueTasks.isEmpty {
                        taskGroup(title: "🔴 오늘 / 지연됨", items: overdueTasks)
                    }
                    if !upcomingTasks.isEmpty {
                        taskGroup(title: "📅 예정 및 일반 할 일", items: upcomingTasks)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        .background(CraftTheme.windowBg)
        .task {
            await loadTasks()
        }
    }

    @ViewBuilder
    private func taskGroup(title: String, items: [TaskAgendaItem]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .bold))
                Spacer()
                Text("\(items.count)건")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(CraftTheme.surfaceMuted)

            Divider().overlay(CraftTheme.border)

            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.chatName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(CraftTheme.textPrimary)
                            Text(item.title)
                                .font(.system(size: 12.5))
                                .foregroundColor(CraftTheme.textSecondary)
                        }
                        HStack(spacing: 8) {
                            Text(item.assigneeName)
                            if !item.date.isEmpty {
                                Text("· \(item.date)")
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                    }
                    Spacer()

                    let stage = Stage(rawValue: item.stage) ?? .new
                    Text(stage.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(stage.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(stage.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))

                    Button("대화 열기 →") {
                        inbox.selectRoom(item.chatId)
                    }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if idx < items.count - 1 {
                    Divider().overlay(CraftTheme.border)
                }
            }
        }
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.border, lineWidth: 1))
    }

    private func loadTasks() async {
        loading = true
        error = ""
        defer { loading = false }
        do {
            let data = try await inbox.request("/api/tasks")
            let resp = try JSONDecoder().decode(TasksResponse.self, from: data)
            today = resp.today
            tasks = resp.tasks
        } catch {
            self.error = error.localizedDescription
        }
    }
}
