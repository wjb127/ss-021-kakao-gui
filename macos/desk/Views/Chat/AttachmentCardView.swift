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

// MARK: - 말풍선 안 첨부 그림
// SwiftUI 카드를 텍스트뷰에 끼워 넣는 방식(NSTextAttachmentViewProvider)은 가끔 그려지지 않아
// 사진은 썸네일 이미지로, 파일은 직접 그린 카드 이미지로 넣는다.

enum MediaRenderer {
    /// 사진 캐시. NSCache 는 메모리가 빠듯하면 시스템이 마음대로 비워서
    /// '그림 → 비워짐 → 다시 읽기 → 화면 다시 짜기' 가 끝없이 돌며 사진이 깜빡였다.
    /// 그래서 정해진 개수만 들고 가장 오래 안 쓴 것부터 빼는 캐시를 쓴다
    @MainActor private static var lru = ImageLRU(limit: 240)
    /// 한 번이라도 그려서 알림을 보낸 사진. 다시 읽을 때는 화면 다시 짜기 알림을 보내지 않는다 (반복 차단)
    @MainActor private static var notified: Set<String> = []
    static let maxPhotoSide: CGFloat = 240

    /// 다운로드된 첨부 파일 목록 (여러 장 사진은 폴더)
    static func localFiles(for entry: Entry) -> [URL] {
        guard let path = entry.localFilePath, !path.isEmpty else { return [] }
        let media = DownloadedMedia(path: path, paths: nil, partial: nil, count: nil, expectedCount: nil)
        let files = (try? media.files(messageID: entry.id)) ?? []
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static let renderedNotification = Notification.Name("MediaRendererDidRender")
    @MainActor private static var loading: Set<String> = []

    /// 말풍선에 넣을 그림. 파일 읽기는 메인 스레드에서 하지 않는다
    /// (다운로드 폴더 권한 확인창이 뜨면 앱 전체가 멈추기 때문). 처음엔 카드, 읽히면 사진으로 바뀐다
    @MainActor
    static func image(for entry: Entry) -> NSImage {
        guard let path = entry.localFilePath, !path.isEmpty else {
            return card(for: entry, downloaded: false, loading: false)
        }
        let key = "\(entry.id)|\(path)" as NSString
        if let hit = lru.get(key as String) { return hit }
        if !loading.contains(key as String) {
            loading.insert(key as String)
            let box = EntryBox(entry)
            Task.detached(priority: .userInitiated) {
                let rendered = render(box.entry)
                await MainActor.run {
                    lru.set(key as String, rendered.image)
                    loading.remove(key as String)
                    // 처음 그린 사진만 화면을 다시 짠다. 캐시에서 밀려 다시 읽은 경우엔 다음 갱신 때 반영
                    if notified.insert(key as String).inserted {
                        NotificationCenter.default.post(name: renderedNotification, object: nil)
                    }
                }
            }
        }
        return card(for: entry, downloaded: true, loading: true)
    }

    private final class EntryBox: @unchecked Sendable {
        let entry: Entry
        init(_ entry: Entry) { self.entry = entry }
    }

    private final class ImageBox: @unchecked Sendable {
        let image: NSImage
        init(_ image: NSImage) { self.image = image }
    }

    private static func render(_ entry: Entry) -> ImageBox {
        let files = localFiles(for: entry)
        if entry.isPhoto, !files.isEmpty {
            let thumbs = files.prefix(4).compactMap { thumbnail($0, maxPixel: 520) }
            if !thumbs.isEmpty {
                return ImageBox(thumbs.count == 1 ? single(thumbs[0]) : grid(thumbs, total: files.count))
            }
        }
        return ImageBox(card(for: entry, downloaded: !files.isEmpty, loading: false))
    }

    /// 백그라운드에서 파일 목록을 읽는다
    static func localFilesAsync(for entry: Entry) async -> [URL] {
        let box = EntryBox(entry)
        return await Task.detached(priority: .userInitiated) { localFiles(for: box.entry) }.value
    }

    private static func thumbnail(_ url: URL, maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func fitted(_ size: NSSize) -> NSSize {
        guard size.width > 0, size.height > 0 else { return NSSize(width: maxPhotoSide, height: maxPhotoSide) }
        let scale = min(maxPhotoSide / size.width, maxPhotoSide / size.height)
        // 너무 가늘거나 낮은 사진도 클릭하기 쉽게 최소 크기를 둔다
        return NSSize(width: max(72, round(size.width * scale)), height: max(48, round(size.height * scale)))
    }

    private static func single(_ thumb: NSImage) -> NSImage {
        let size = fitted(thumb.size)
        return NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            thumb.draw(in: aspectFill(thumb.size, in: rect))
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.withAlphaComponent(0.08).setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
    }

    private static func grid(_ thumbs: [NSImage], total: Int) -> NSImage {
        let side: CGFloat = 116, gap: CGFloat = 4
        let rows = thumbs.count > 2 ? 2 : 1
        let size = NSSize(width: side * 2 + gap, height: side * CGFloat(rows) + gap * CGFloat(rows - 1))
        return NSImage(size: size, flipped: true) { _ in
            for (i, thumb) in thumbs.enumerated() {
                let col = CGFloat(i % 2), row = CGFloat(i / 2)
                var cell = NSRect(x: col * (side + gap), y: row * (side + gap), width: side, height: side)
                // 3장이면 마지막 칸을 가로로 채운다
                if thumbs.count == 3 && i == 2 { cell.size.width = side * 2 + gap }
                let path = NSBezierPath(roundedRect: cell, xRadius: 8, yRadius: 8)
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                thumb.draw(in: aspectFill(thumb.size, in: cell), from: .zero, operation: .sourceOver,
                           fraction: 1, respectFlipped: true, hints: nil)
                if i == thumbs.count - 1 && total > thumbs.count {
                    NSColor.black.withAlphaComponent(0.45).setFill()
                    cell.fill()
                    let label = NSAttributedString(string: "+\(total - thumbs.count)", attributes: [
                        .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
                        .foregroundColor: NSColor.white
                    ])
                    let ls = label.size()
                    label.draw(at: NSPoint(x: cell.midX - ls.width / 2, y: cell.midY - ls.height / 2))
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
    }

    private static func aspectFill(_ img: NSSize, in rect: NSRect) -> NSRect {
        guard img.width > 0, img.height > 0 else { return rect }
        let scale = max(rect.width / img.width, rect.height / img.height)
        let w = img.width * scale, h = img.height * scale
        return NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    private static func card(for entry: Entry, downloaded: Bool, loading: Bool) -> NSImage {
        let symbol: String = {
            switch entry.type {
            case "video": return "film"
            case "audio": return "waveform"
            case "file": return "doc.fill"
            default: return "photo"
            }
        }()
        let subtitle: String = {
            if loading { return "불러오는 중…" }
            if downloaded { return entry.isPhoto ? "클릭해서 크게 보기 · 우클릭 메뉴" : "클릭해서 열기 · 우클릭 메뉴" }
            if entry.hasDownloadUrl { return "클릭해서 다운로드" }
            return "원본 링크 없음"
        }()
        let title = entry.mediaTitle
        let size = NSSize(width: 250, height: 56)
        return NSImage(size: size, flipped: true) { rect in
            let box = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
            NSColor(CraftTheme.surfaceElevated).setFill()
            path.fill()
            NSColor(CraftTheme.border).setStroke()
            path.lineWidth = 1
            path.stroke()

            let iconBox = NSRect(x: 10, y: 10, width: 36, height: 36)
            let iconBg = downloaded ? NSColor(CraftTheme.badgeGreenBg) : NSColor(CraftTheme.surfaceMuted)
            iconBg.setFill()
            NSBezierPath(roundedRect: iconBox, xRadius: 8, yRadius: 8).fill()
            let tint = downloaded ? NSColor(CraftTheme.badgeGreenText) : NSColor(CraftTheme.textSecondary)
            if let icon = NSImage(systemSymbolName: downloaded ? symbol : "arrow.down.circle", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .medium)) {
                let tinted = NSImage(size: icon.size, flipped: false) { r in
                    icon.draw(in: r)
                    tint.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let o = NSPoint(x: iconBox.midX - icon.size.width / 2, y: iconBox.midY - icon.size.height / 2)
                tinted.draw(in: NSRect(origin: o, size: icon.size), from: .zero, operation: .sourceOver,
                            fraction: 1, respectFlipped: true, hints: nil)
            }

            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor(CraftTheme.textPrimary),
                .paragraphStyle: para
            ]).draw(in: NSRect(x: 56, y: 11, width: rect.width - 66, height: 17))
            NSAttributedString(string: subtitle, attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor(CraftTheme.textMuted),
                .paragraphStyle: para
            ]).draw(in: NSRect(x: 56, y: 30, width: rect.width - 66, height: 16))
            return true
        }
    }
}

// MARK: - 첨부 동작 (클릭·우클릭 메뉴 공용)

@MainActor
enum MediaActions {
    enum Kind { case primary, open, reveal, copyPath, copyImage, download }

    private static var running: Set<String> = []

    static func perform(_ kind: Kind, inbox: InboxStore, room: Room, entry: Entry) {
        Task { await run(kind, inbox: inbox, room: room, entry: entry) }
    }

    private static func run(_ kind: Kind, inbox: InboxStore, room: Room, entry: Entry) async {
        var files = await MediaRenderer.localFilesAsync(for: entry)
        if kind == .copyPath {
            guard let path = entry.localFilePath, !path.isEmpty, !files.isEmpty else {
                inbox.showToast("아직 다운로드되지 않은 첨부예요", style: .error)
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
            inbox.showToast("파일 경로를 복사했어요")
            return
        }
        // 파일이 없거나(지워짐 포함) 다시 받기를 고르면 서버에서 받는다
        if files.isEmpty || kind == .download {
            guard entry.hasDownloadUrl else {
                inbox.showToast("원본 링크가 없어 받을 수 없어요", style: .error)
                return
            }
            guard !running.contains(entry.id) else { return }
            running.insert(entry.id)
            defer { running.remove(entry.id) }
            inbox.showToast("\(entry.mediaLabel) 받는 중…", style: .loading)
            do {
                let data = try await inbox.request(
                    "/api/download-attachment",
                    body: ["chatId": room.id, "messageId": entry.id],
                    timeout: 180
                )
                let media = try JSONDecoder().decode(DownloadedMedia.self, from: data)
                files = try media.files(messageID: entry.id)
                if media.partial == true {
                    inbox.showToast("일부만 받았어요 · 다시 받기를 눌러 주세요", style: .error)
                } else {
                    inbox.updateAttachmentPath(roomId: room.id, messageId: entry.id, path: media.path)
                }
            } catch {
                inbox.showToast("다운로드 실패: \(error.localizedDescription)", style: .error)
                return
            }
            if kind == .download || kind == .primary && !entry.isPhoto {
                inbox.showToast("\(files.count)개 다운로드 완료")
                if kind == .download { return }
            }
        }
        guard !files.isEmpty else { return }
        switch kind {
        case .primary, .open:
            if entry.isPhoto {
                inbox.toastMessage = nil
                inbox.photoViewer = PhotoViewerState(files: files, index: 0)
            } else if let first = files.first {
                NSWorkspace.shared.open(first)
            }
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting(files)
        case .copyImage:
            do {
                try DownloadedMedia.copyImages(files, to: .general)
                inbox.showToast("사진 \(files.count)장을 복사했어요")
            } catch {
                inbox.showToast("사진을 복사하지 못했어요", style: .error)
            }
        case .copyPath, .download:
            break
        }
    }

    static func menu(inbox: InboxStore, room: Room, entry: Entry) -> NSMenu {
        let menu = NSMenu()
        let downloaded = !(entry.localFilePath ?? "").isEmpty
        func add(_ title: String, _ kind: Kind, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: #selector(MenuTarget.fire(_:)), keyEquivalent: "")
            item.target = MenuTarget.shared
            item.representedObject = MenuPayload(kind: kind, inbox: inbox, room: room, entry: entry)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        add(entry.isPhoto ? "크게 보기" : "열기", .open, enabled: downloaded || entry.hasDownloadUrl)
        add("Finder에서 보기", .reveal, enabled: downloaded || entry.hasDownloadUrl)
        add("경로 복사", .copyPath, enabled: downloaded)
        if entry.isPhoto {
            add("사진 복사", .copyImage, enabled: downloaded || entry.hasDownloadUrl)
        }
        menu.addItem(.separator())
        add(downloaded ? "다시 다운로드" : "다운로드", .download, enabled: entry.hasDownloadUrl)
        return menu
    }

    private final class MenuPayload: NSObject {
        let kind: Kind, inbox: InboxStore, room: Room, entry: Entry
        init(kind: Kind, inbox: InboxStore, room: Room, entry: Entry) {
            self.kind = kind; self.inbox = inbox; self.room = room; self.entry = entry
        }
    }

    @MainActor private final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        @objc func fire(_ sender: NSMenuItem) {
            guard let p = sender.representedObject as? MenuPayload else { return }
            MediaActions.perform(p.kind, inbox: p.inbox, room: p.room, entry: p.entry)
        }
    }
}

/// 개수 제한 캐시 (가장 오래 안 쓴 것부터 뺀다). 메인 스레드에서만 쓴다
struct ImageLRU {
    let limit: Int
    private var items: [String: NSImage] = [:]
    private var order: [String] = []

    init(limit: Int) { self.limit = limit }

    mutating func get(_ key: String) -> NSImage? {
        guard let hit = items[key] else { return nil }
        touch(key)
        return hit
    }

    mutating func set(_ key: String, _ image: NSImage) {
        items[key] = image
        touch(key)
        while order.count > limit {
            items.removeValue(forKey: order.removeFirst())
        }
    }

    private mutating func touch(_ key: String) {
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
        order.append(key)
    }
}
