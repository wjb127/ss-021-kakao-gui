import SwiftUI
import AppKit
import QuickLookUI

@MainActor
final class QuickLookPreviewCoordinator: NSObject, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookPreviewCoordinator()
    private var items: [URL] = []

    func preview(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        self.items = urls
        if let panel = QLPreviewPanel.shared() {
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
        } else {
            NSWorkspace.shared.open(urls[0])
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        items.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items[index] as NSURL
    }
}

struct AttachmentCardView: View {
    @ObservedObject var inbox: InboxStore
    let room: Room
    let entry: Entry

    @State private var busy = false
    @State private var statusMessage = ""
    @State private var thumbnails: [NSImage] = []
    @State private var resolvedFiles: [URL] = []

    private var localPath: String? { entry.localFilePath }
    private var isDownloaded: Bool { !(localPath ?? "").isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header
            HStack(spacing: 8) {
                Text(iconChar)
                    .font(.system(size: 13))
                Text(entry.mediaTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                statusBadge
            }

            // Thumbnail Grid for downloaded photos
            if entry.isPhoto && !thumbnails.isEmpty {
                let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: thumbnails.count == 1 ? 1 : 2)
                LazyVGrid(columns: cols, spacing: 6) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { idx, image in
                        Button {
                            if !resolvedFiles.isEmpty {
                                let ordered = idx < resolvedFiles.count
                                    ? [resolvedFiles[idx]] + resolvedFiles.enumerated().filter { $0.offset != idx }.map(\.element)
                                    : resolvedFiles
                                QuickLookPreviewCoordinator.shared.preview(ordered)
                            }
                        } label: {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(height: thumbnails.count == 1 ? 130 : 72)
                                .frame(maxWidth: .infinity)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(CraftTheme.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("클릭해 QuickLook으로 크게 보기")
                    }
                }
            }

            // Actions
            HStack(spacing: 5) {
                if isDownloaded {
                    Button("열기") { Task { await perform(action: .open) } }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    Button("Finder 폴더") { Task { await perform(action: .reveal) } }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    Button("경로 복사") { copyPath() }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    if entry.isPhoto {
                        Button("사진 복사") { Task { await perform(action: .copyImage) } }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                } else if entry.hasDownloadUrl {
                    Button("⬇ 다운로드") { Task { await perform(action: .downloadOnly) } }
                        .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                    if entry.isPhoto {
                        Button("저장 후 사진 복사") { Task { await perform(action: .copyImage) } }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                }
                if busy {
                    ProgressView().controlSize(.small)
                }
            }
            .disabled(busy)

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.textSecondary)
            }
        }
        .padding(9)
        .frame(minWidth: 260, alignment: .leading)
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(CraftTheme.border, lineWidth: 1)
        )
        .task(id: localPath) {
            await loadLocalThumbnails()
        }
    }

    private var iconChar: String {
        switch entry.type {
        case "video": return "🎥"
        case "file": return "📦"
        case "audio": return "🎙"
        default: return "🖼"
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        let label = isDownloaded ? "다운로드됨" : (entry.hasDownloadUrl ? "미다운로드" : "원본없음")
        let bg = isDownloaded ? CraftTheme.badgeGreenBg : (entry.hasDownloadUrl ? CraftTheme.badgeAmberBg : CraftTheme.surfaceMuted)
        let fg = isDownloaded ? CraftTheme.badgeGreenText : (entry.hasDownloadUrl ? CraftTheme.badgeAmberText : CraftTheme.textMuted)
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
    }

    private enum ActionKind {
        case downloadOnly, open, reveal, copyImage
    }

    private func loadLocalThumbnails() async {
        guard entry.isPhoto, let localPath, !localPath.isEmpty else {
            thumbnails = []
            resolvedFiles = []
            return
        }
        let msgId = entry.id
        let loaded: ([URL], [Data]) = await Task.detached(priority: .utility) {
            let dummy = DownloadedMedia(path: localPath, paths: nil, partial: nil, count: nil, expectedCount: nil)
            let files = (try? dummy.files(messageID: msgId)) ?? []
            let rawDatas = files.prefix(4).compactMap { try? Data(contentsOf: $0) }
            return (files, rawDatas)
        }.value
        if !Task.isCancelled {
            resolvedFiles = loaded.0
            thumbnails = loaded.1.compactMap { NSImage(data: $0) }
        }
    }

    private func copyPath() {
        guard let localPath else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(localPath, forType: .string)
        statusMessage = "경로 복사됨"
        inbox.showToast("로컬 파일 경로를 복사했습니다")
    }

    private func perform(action: ActionKind) async {
        guard !busy else { return }
        busy = true
        statusMessage = ""
        defer { busy = false }
        do {
            let data = try await inbox.request(
                "/api/download-attachment",
                body: ["chatId": room.id, "messageId": entry.id],
                timeout: 180
            )
            let media = try JSONDecoder().decode(DownloadedMedia.self, from: data)
            guard inbox.logged, inbox.selected == room.id else { return }
            let files = try media.files(messageID: entry.id)

            switch action {
            case .open:
                if entry.isPhoto {
                    QuickLookPreviewCoordinator.shared.preview(files)
                } else if let first = files.first {
                    NSWorkspace.shared.open(first)
                }
            case .reveal:
                NSWorkspace.shared.activateFileViewerSelecting(files)
            case .copyImage:
                try DownloadedMedia.copyImages(files, to: .general)
                inbox.showToast("\(files.count)개 사진을 클립보드에 복사했습니다")
            case .downloadOnly:
                inbox.showToast("\(files.count)개 첨부 다운로드 완료")
            }

            if media.partial == true {
                statusMessage = "일부만 저장됨 · 다시 시도해 주세요"
            } else {
                inbox.updateAttachmentPath(roomId: room.id, messageId: entry.id, path: media.path)
                statusMessage = action == .copyImage ? "\(files.count)개 복사됨" : "\(files.count)개 저장됨"
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
