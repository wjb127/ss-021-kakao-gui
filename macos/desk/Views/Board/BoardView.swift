import SwiftUI

struct BoardView: View {
    @ObservedObject var inbox: InboxStore
    @ObservedObject private var stageColors = StageColors.shared

    private var clientRooms: [Room] {
        inbox.rooms
            .filter { !inbox.admin || $0.category == "client" }
            .sorted {
                ($0.board?.position ?? 0) < ($1.board?.position ?? 0)
                || ($0.last_message_at ?? "") > ($1.last_message_at ?? "")
            }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Text("고객 진행 보드")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(CraftTheme.textPrimary)
                    Text("고객 전용 · \(clientRooms.count)개")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.badgeBlueText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(CraftTheme.badgeBlueBg, in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
                Text(inbox.admin ? "카드를 끌어 단계를 이동하거나 클릭해 대화로 이동하세요" : "진행 단계는 관리자가 변경할 수 있습니다")
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            GeometryReader { bounds in
                let colWidth = max(205, (bounds.size.width - 32 - 50) / 6)
                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Stage.allCases, id: \.self) { stage in
                            let column = clientRooms.filter { $0.stageEnum == stage }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(stage.title)
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundColor(CraftTheme.textPrimary)
                                    Spacer()
                                    Text(String(column.count))
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundColor(CraftTheme.textMuted)
                                }
                                .padding(.bottom, 2)

                                ForEach(column) { room in
                                    BoardCardView(inbox: inbox, room: room, currentStage: stage)
                                }
                            }
                            .padding(10)
                            .frame(width: colWidth, alignment: .topLeading)
                            .frame(minHeight: max(220, bounds.size.height - 28), alignment: .topLeading)
                            .background(CraftTheme.boardColBg, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(CraftTheme.border, lineWidth: 1)
                            )
                            .overlay(alignment: .top) {
                                Capsule()
                                    .fill(stage.accentColor)
                                    .frame(height: 3)
                                    .padding(.horizontal, 3)
                            }
                            .dropDestination(for: String.self) { ids, _ in
                                guard inbox.admin, let id = ids.first, let room = inbox.rooms.first(where: { $0.id == id }) else {
                                    return false
                                }
                                Task { await inbox.move(room, to: stage) }
                                return true
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
        .background(CraftTheme.windowBg)
    }
}

private struct BoardCardView: View {
    @ObservedObject var inbox: InboxStore
    let room: Room
    let currentStage: Stage

    @State private var memoExpanded = false
    @State private var memoText = ""
    @State private var memoLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    inbox.selectRoom(room.id)
                } label: {
                    Text(room.safeName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(CraftTheme.textPrimary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)

                Spacer()

                if room.unread_count > 0 {
                    Text(room.unread_count > 99 ? "99+" : String(room.unread_count))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 17, minHeight: 17)
                        .fixedSize()
                        .background(CraftTheme.badgeRed, in: Capsule())
                }
            }

            if let preview = room.last_message_preview, !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textSecondary)
                    .lineLimit(2)
            }

            if memoExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    if !memoLoaded {
                        Text("메모 불러오는 중…")
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.textMuted)
                    } else {
                        Text(memoText.isEmpty ? "메모 없음" : memoText)
                            .font(.system(size: 11))
                            .foregroundColor(CraftTheme.textSecondary)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            HStack {
                Text("\(room.member_count)명 · \(room.relativeTime)")
                    .font(.system(size: 10.5))
                    .foregroundColor(CraftTheme.textMuted)
                Spacer()
                Button {
                    memoExpanded.toggle()
                    if memoExpanded && !memoLoaded {
                        Task { await loadMemo() }
                    }
                } label: {
                    Image(systemName: memoExpanded ? "note.text.badge.minus" : "note.text")
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("메모 보기")

                if inbox.admin {
                    Menu {
                        ForEach(Stage.allCases, id: \.self) { target in
                            Button(target.title) {
                                Task { await inbox.move(room, to: target) }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.textSecondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
        .shadow(color: Color(hex: 0x18221C, alpha: 0.04), radius: 2, y: 1)
        .draggable(room.id)
        .dropDestination(for: String.self) { ids, _ in
            guard inbox.admin, let id = ids.first, id != room.id,
                  let source = inbox.rooms.first(where: { $0.id == id }) else {
                return false
            }
            Task { await inbox.move(source, to: currentStage, before: room) }
            return true
        }
    }

    private func loadMemo() async {
        let encoded = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
        if let data = try? await inbox.request("/api/memo?chatId=\(encoded)") {
            struct MemoResp: Decodable { let content: String? }
            memoText = (try? JSONDecoder().decode(MemoResp.self, from: data).content) ?? ""
            memoLoaded = true
        }
    }
}
