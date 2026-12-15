import Photos
import QuickLook
import SwiftUI
import UIKit

/// 사진 크게 보기 대상 (전체 화면 갤러리)
struct GalleryItem: Identifiable, Equatable {
    let chatId: String
    let entry: Entry
    var index: Int
    var id: String { entry.id }
}

/// 대화창이 들고 있는 첨부 화면 띄우기 상태. 말풍선 안 버튼이 여기에 요청한다
@MainActor
final class MediaPresenter: ObservableObject {
    @Published var gallery: GalleryItem?
}

// MARK: - 첨부 동작 (데스크 MediaActions: 탭·길게 누름 메뉴 공용)

@MainActor
enum MediaActions {
    enum Kind { case primary, share, copyImage, download, redownload }

    private static var running: Set<String> = []

    static func perform(_ kind: Kind, store: MobileStore, presenter: MediaPresenter, chatId: String, entry: Entry) {
        Task { await run(kind, store: store, presenter: presenter, chatId: chatId, entry: entry) }
    }

    private static func run(_ kind: Kind, store: MobileStore, presenter: MediaPresenter, chatId: String, entry: Entry) async {
        let loader = store.attachments
        var entry = entry
        // 아직 안 받았거나 다시 받기를 고르면 서버에 받기를 시킨다 (데스크와 같이 force 없이. 앱 캐시만 비운다)
        if !entry.isDownloaded || kind == .download || kind == .redownload {
            guard entry.hasDownloadUrl else {
                store.showToast("원본 링크가 없어 받을 수 없어요", style: .error)
                return
            }
            guard !running.contains(entry.id) else { return }
            running.insert(entry.id)
            defer { running.remove(entry.id) }
            store.showToast("\(entry.attachmentLabel) 받는 중…", style: .loading)
            do {
                if kind == .redownload { loader.removeCached(chatId: chatId, messageId: entry.id) }
                let media = try await loader.download(chatId: chatId, messageId: entry.id)
                if media.partial == true {
                    store.showToast("일부만 받았어요 · 다시 받기를 눌러 주세요", style: .error)
                    return
                }
                store.updateAttachmentPath(roomId: chatId, messageId: entry.id, path: media.path)
                entry.localFilePath = media.path ?? entry.localFilePath
                if kind == .download || kind == .redownload || (kind == .primary && !entry.isPhoto) {
                    store.showToast("\(media.paths?.count ?? max(1, loader.expectedCount(entry)))개 다운로드 완료")
                    if kind != .primary { return }
                }
            } catch {
                store.showToast("다운로드 실패: \(error.localizedDescription)", style: .error)
                return
            }
        }
        switch kind {
        case .primary:
            if entry.isPhoto {
                store.hideToast()
                presenter.gallery = GalleryItem(chatId: chatId, entry: entry, index: 0)
            } else {
                guard let url = await fetchFiles(store: store, chatId: chatId, entry: entry, limit: 1).first else { return }
                store.hideToast()
                UIKitPresenter.quickLook([url])
            }
        case .share:
            let urls = await fetchFiles(store: store, chatId: chatId, entry: entry)
            guard !urls.isEmpty else { return }
            store.hideToast()
            UIKitPresenter.share(urls)
        case .copyImage:
            let urls = await fetchFiles(store: store, chatId: chatId, entry: entry)
            guard !urls.isEmpty else { return }
            var images: [UIImage] = []
            // 여러 장은 한꺼번에 메모리에 올라가므로 작게 푼다
            let side = urls.count > 1 ? 1600 : AttachmentLoader.fullPixel
            for url in urls {
                if let image = await AttachmentLoader.decode(url, maxPixel: side) { images.append(image) }
            }
            if images.isEmpty {
                store.showToast("사진을 복사하지 못했어요", style: .error)
            } else {
                UIPasteboard.general.images = images
                store.showToast("사진 \(images.count)장을 복사했어요")
            }
        case .download, .redownload:
            break
        }
    }

    /// 앱 캐시에 받아 둔 파일. 없으면 서버에서 받는다 (진행 토스트 포함)
    private static func fetchFiles(store: MobileStore, chatId: String, entry: Entry, limit: Int = .max) async -> [URL] {
        store.showToast("\(entry.attachmentLabel) 불러오는 중…", style: .loading)
        do {
            let urls = try await store.attachments.files(chatId: chatId, entry: entry, limit: limit)
            if urls.isEmpty { store.showToast("첨부파일을 찾을 수 없어요. 다시 다운로드해 주세요.", style: .error) }
            return urls
        } catch {
            store.showToast("불러오기 실패: \(error.localizedDescription)", style: .error)
            return []
        }
    }
}

/// UIKit 화면(훑어보기·공유)을 맨 위 화면에서 띄운다
@MainActor
enum UIKitPresenter {
    private final class QuickLookSource: NSObject, QLPreviewControllerDataSource {
        let urls: [URL]
        init(urls: [URL]) { self.urls = urls }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { urls.count }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            urls[index] as NSURL
        }
    }

    /// QLPreviewController 의 dataSource 는 약한 참조라 여기서 붙잡아 둔다
    private static var quickLookSource: QuickLookSource?

    static func top() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var vc = scene?.windows.first { $0.isKeyWindow }?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    /// 파일 열기 (훑어보기. 공유 버튼은 훑어보기 화면에 있다)
    static func quickLook(_ urls: [URL]) {
        guard !urls.isEmpty, let top = top() else { return }
        let source = QuickLookSource(urls: urls)
        quickLookSource = source
        let controller = QLPreviewController()
        controller.dataSource = source
        top.present(controller, animated: true)
    }

    static func share(_ urls: [URL]) {
        guard !urls.isEmpty, let top = top() else { return }
        top.present(UIActivityViewController(activityItems: urls, applicationActivities: nil), animated: true)
    }
}

// MARK: - 말풍선 안 첨부 (사진 썸네일·그리드 또는 파일 카드 + 아래 상태·버튼 줄)

struct AttachmentBlock: View {
    @EnvironmentObject var store: MobileStore
    @EnvironmentObject var presenter: MediaPresenter
    let chatId: String
    let entry: Entry

    @State private var images: [UIImage] = []
    @State private var total = 0
    @State private var loading = false
    @State private var failed = false

    static let maxPhotoSide: CGFloat = 240

    private var loadKey: String { "\(entry.id)|\(entry.localFilePath ?? "")" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                MediaActions.perform(.primary, store: store, presenter: presenter, chatId: chatId, entry: entry)
            } label: {
                if entry.isPhoto && !images.isEmpty {
                    photoView
                } else {
                    MediaCard(entry: entry, subtitle: subtitle)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.isPhoto ? "사진 크게 보기" : "\(entry.mediaTitle) 열기")
            actionLine
        }
        .task(id: loadKey) { await loadThumbnails() }
    }

    private var subtitle: String {
        if loading { return "불러오는 중…" }
        if entry.isDownloaded {
            if failed { return "탭해서 다시 불러오기" }
            return entry.isPhoto ? "탭해서 크게 보기 · 길게 눌러 메뉴" : "탭해서 열기 · 길게 눌러 메뉴"
        }
        if entry.hasDownloadUrl { return "탭해서 다운로드" }
        return "원본 링크 없음"
    }

    // MARK: 사진

    @ViewBuilder private var photoView: some View {
        if images.count == 1 {
            let size = Self.fitted(images[0].size)
            Image(uiImage: images[0])
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.border, lineWidth: 1))
        } else {
            grid
        }
    }

    /// 여러 장: 2×2 (3장이면 마지막 칸을 가로로 채움), 4장 넘으면 마지막 칸에 "+N"
    private var grid: some View {
        let side: CGFloat = 116, gap: CGFloat = 4
        return VStack(spacing: gap) {
            ForEach(0..<((images.count + 1) / 2), id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(row * 2..<min(row * 2 + 2, images.count), id: \.self) { i in
                        let wide = images.count == 3 && i == 2
                        cell(i, width: wide ? side * 2 + gap : side, height: side)
                    }
                }
            }
        }
    }

    private func cell(_ i: Int, width: CGFloat, height: CGFloat) -> some View {
        Image(uiImage: images[i])
            .resizable()
            .scaledToFill()
            .frame(width: width, height: height)
            .overlay {
                if i == images.count - 1 && total > images.count {
                    ZStack {
                        CraftTheme.photoOverlay
                        Text("+\(total - images.count)")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(CraftTheme.viewerText)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// 데스크 fitted: 긴 변 240, 너무 가늘거나 낮은 사진도 누르기 쉽게 최소 72×48
    static func fitted(_ size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: maxPhotoSide, height: maxPhotoSide) }
        let scale = min(maxPhotoSide / size.width, maxPhotoSide / size.height)
        return CGSize(width: max(72, (size.width * scale).rounded()), height: max(48, (size.height * scale).rounded()))
    }

    private func loadThumbnails() async {
        failed = false
        guard entry.isPhoto, entry.isDownloaded else { images = []; return }
        let loader = store.attachments
        // 메모리 캐시에 있으면 깜빡임 없이 바로
        let expected = min(4, loader.expectedCount(entry))
        let cached = (0..<expected).compactMap { loader.cachedThumbnail(chatId: chatId, messageId: entry.id, index: $0) }
        if cached.count == expected {
            images = cached
            total = loader.expectedCount(entry)
            return
        }
        loading = true
        defer { loading = false }
        do {
            let result = try await loader.thumbnails(chatId: chatId, entry: entry)
            guard !Task.isCancelled else { return }
            images = result.images
            total = result.total
            failed = result.images.isEmpty
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    // MARK: 아래 상태·버튼 줄 (데스크 mediaActionLine. 맥 전용 '폴더·경로복사'는 뺐다)

    @ViewBuilder private var actionLine: some View {
        if entry.isDownloaded {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("● 다운로드됨")
                        .foregroundColor(CraftTheme.badgeGreenText)
                    if let path = entry.localFilePath {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .foregroundColor(CraftTheme.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .font(.system(size: 10.5))
                HStack(spacing: 14) {
                    linkButton(entry.isPhoto ? "크게 보기" : "열기", .primary)
                    linkButton("공유", .share)
                    if entry.isPhoto { linkButton("사진복사", .copyImage) }
                    // 문자 첨부는 수집기 사본으로 보이는 중 → 다운로드 폴더에 받을 수 있게
                    if entry.smsNeedsDownload { linkButton("다운로드", .download) }
                    else if entry.hasDownloadUrl { linkButton("다시 다운로드", .redownload) }
                }
            }
        } else if entry.hasDownloadUrl {
            HStack(spacing: 14) {
                Text("● 미다운로드")
                    .font(.system(size: 10.5))
                    .foregroundColor(CraftTheme.badgeAmberText)
                linkButton("다운로드", .download)
            }
        } else {
            Text("● 원본없음   (URL 만료/없음)")
                .font(.system(size: 10.5))
                .foregroundColor(CraftTheme.textMuted)
        }
    }

    private func linkButton(_ title: String, _ kind: MediaActions.Kind) -> some View {
        Button(title) {
            MediaActions.perform(kind, store: store, presenter: presenter, chatId: chatId, entry: entry)
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
        .foregroundColor(CraftTheme.accent)
        .frame(minHeight: 28)
        .contentShape(Rectangle())
    }
}

/// 파일·동영상·음성(또는 아직 안 받은 사진) 카드 (데스크 MediaRenderer.card)
struct MediaCard: View {
    let entry: Entry
    let subtitle: String

    private var symbol: String {
        guard entry.isDownloaded else { return "arrow.down.circle" }
        switch entry.type {
        case "video": return "film"
        case "audio": return "waveform"
        case "file": return "doc.fill"
        default: return "photo"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(entry.isDownloaded ? CraftTheme.badgeGreenText : CraftTheme.textSecondary)
                .frame(width: 36, height: 36)
                .background(entry.isDownloaded ? CraftTheme.badgeGreenBg : CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.mediaTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.textMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 250, alignment: .leading)
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.border, lineWidth: 1))
        .contentShape(Rectangle())
    }
}
