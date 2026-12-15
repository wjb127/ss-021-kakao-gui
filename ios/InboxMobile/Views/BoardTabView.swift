import SwiftUI

/// 보드 탭 (데스크 BoardView). 아이폰은 6단계를 가로 칩으로 고르고 그 단계의 카드 목록을 본다.
/// 카드를 누르면 인박스 대화창, 길게 누르면 단계 이동 · 같은 단계 안 위/아래 이동 (관리자만)
struct BoardTabView: View {
    @EnvironmentObject var store: MobileStore
    /// 설정에서 단계 색을 바꾸면 바로 다시 그린다
    @ObservedObject private var stageColors = StageColors.shared
    @AppStorage("mobile.boardStage") private var stageRaw = Stage.new.rawValue

    private var stage: Stage { Stage(rawValue: stageRaw) ?? .new }

    var body: some View {
        let boardRooms = BoardOrder.boardRooms(store.rooms, admin: store.isAdmin)
        let column = boardRooms.filter { $0.stageEnum == stage }
        NavigationStack {
            VStack(spacing: 0) {
                if !store.issue.isEmpty { IssueBanner(text: store.issue) }
                header(count: boardRooms.count)
                stageChips(boardRooms)
                Rectangle().fill(CraftTheme.border).frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(column.enumerated()), id: \.element.id) { index, room in
                            BoardCard(
                                room: room,
                                unread: room.unread_count,
                                time: DateText.relative(room.last_message_at),
                                preview: room.last_message_preview ?? "",
                                stage: stage,
                                above: index > 0 ? column[index - 1] : nil,
                                below: index + 1 < column.count ? column[index + 1] : nil
                            )
                        }
                    }
                    .padding(12)
                }
                .overlay {
                    if column.isEmpty {
                        Text("이 단계에 카드가 없습니다")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                    }
                }
                .refreshable { await store.loadRooms() }
                .background(CraftTheme.boardColBg)
            }
            .background(CraftTheme.windowBg)
            .navigationTitle("보드")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
    }

    private func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("고객 진행 보드")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
                Text("고객 전용 · \(count)개")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(CraftTheme.badgeBlueText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(CraftTheme.badgeBlueBg, in: RoundedRectangle(cornerRadius: 4))
            }
            Text(store.isAdmin ? "카드를 길게 눌러 단계를 이동하거나 눌러서 대화로 이동하세요" : "진행 단계는 관리자가 변경할 수 있습니다")
                .font(.system(size: 12))
                .foregroundColor(CraftTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    /// 단계 칩: 단계 색 띠 + 이름 + 카드 수 (가로 스크롤)
    private func stageChips(_ boardRooms: [Room]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Stage.allCases, id: \.self) { st in
                    let on = st == stage
                    let color = CraftTheme.stageColor(st)
                    Button {
                        stageRaw = st.rawValue
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(color).frame(width: 8, height: 8)
                            Text(st.title)
                                .font(.system(size: 13, weight: on ? .bold : .medium))
                                .foregroundColor(on ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                            Text(String(boardRooms.filter { $0.stageEnum == st }.count))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundColor(CraftTheme.textMuted)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(on ? CraftTheme.surfaceElevated : CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? color : CraftTheme.border, lineWidth: on ? 1.5 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }
}

/// 보드 카드 (데스크 BoardCardView): 이름 · 안 읽음 / 미리보기 / 메모 펼치기 / 인원 · 시간
private struct BoardCard: View {
    @EnvironmentObject var store: MobileStore
    /// 설정에서 단계 색을 바꾸면 바로 다시 그린다
    @ObservedObject private var stageColors = StageColors.shared
    let room: Room
    // Room == 는 id 만 비교하므로 바뀌는 값은 따로 받는다
    let unread: Int
    let time: String
    let preview: String
    let stage: Stage
    let above: Room?
    let below: Room?

    @State private var memoExpanded = false
    @State private var memoText = ""
    @State private var memoLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(room.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1)
                Spacer()
                if unread > 0 { UnreadCapsule(count: unread) }
            }
            if !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 12.5))
                    .foregroundColor(CraftTheme.textSecondary)
                    .lineLimit(2)
            }
            if memoExpanded {
                if !memoLoaded {
                    Text("메모 불러오는 중…")
                        .font(.system(size: 11.5))
                        .foregroundColor(CraftTheme.textMuted)
                } else {
                    Text(memoText.isEmpty ? "메모 없음" : memoText)
                        .font(.system(size: 12))
                        .foregroundColor(CraftTheme.textSecondary)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            HStack {
                Text("\(room.member_count)명 · \(time)")
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textMuted)
                Spacer()
                Button {
                    memoExpanded.toggle()
                    if memoExpanded && !memoLoaded { Task { await loadMemo() } }
                } label: {
                    Image(systemName: memoExpanded ? "note.text.badge.minus" : "note.text")
                        .font(.system(size: 14))
                        .foregroundColor(CraftTheme.textSecondary)
                        .frame(width: 32, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("메모 보기")
                // 데스크 카드의 단계 이동 버튼 (관리자만)
                if store.isAdmin {
                    Menu {
                        ForEach(Stage.allCases, id: \.self) { target in
                            Button(target.title) { Task { await store.moveStage(room, to: target) } }
                        }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textSecondary)
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("진행 단계 이동")
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
        .overlay(alignment: .leading) {
            // 단계 색 띠 (데스크 칸 위 색 띠)
            RoundedRectangle(cornerRadius: 2)
                .fill(CraftTheme.stageColor(stage))
                .frame(width: 3)
                .padding(.vertical, 8)
        }
        .shadow(color: CraftTheme.cardShadow, radius: 2, y: 1)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { Task { await store.openRoom(room.id) } }
        .contextMenu { if store.isAdmin { moveMenu } }
    }

    @ViewBuilder
    private var moveMenu: some View {
        Menu("진행 단계 이동") {
            ForEach(Stage.allCases, id: \.self) { target in
                Button(target.title) { Task { await store.moveStage(room, to: target) } }
            }
        }
        // 같은 단계 안 순서 (데스크 카드 끌어놓기의 '이 카드 앞에 놓기')
        Button {
            guard let above else { return }
            reorder(target: above, after: false)
        } label: {
            Label("위로 이동", systemImage: "arrow.up")
        }
        .disabled(above == nil)
        Button {
            guard let below else { return }
            reorder(target: below, after: true)
        } label: {
            Label("아래로 이동", systemImage: "arrow.down")
        }
        .disabled(below == nil)
    }

    private func reorder(target: Room, after: Bool) {
        let all = store.rooms
        let moving = all.first { $0.id == room.id } ?? room
        guard let order = BoardOrder.order(all: all, admin: store.isAdmin, moving: moving, stage: stage, target: target, after: after) else { return }
        Task { await store.moveStage(moving, to: stage, order: order) }
    }

    private func loadMemo() async {
        if let text = try? await store.loadMemo(chatId: room.id) {
            memoText = text
            memoLoaded = true
        }
    }
}
