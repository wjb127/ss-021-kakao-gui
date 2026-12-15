import Photos
import SwiftUI
import UIKit

/// 사진 크게 보기 (데스크 PhotoViewerOverlay): 검은 바탕 전체 화면, 좌우로 넘김, 두 번 탭·핀치로 확대.
/// 위 막대: 장수 · 파일 이름 · 공유 · 사진 저장 · 사진복사 · 닫기 (맥 전용 '폴더에서 보기·기본 앱으로 열기'는 뺐다)
struct PhotoGalleryView: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let item: GalleryItem

    @State private var index: Int
    @State private var total: Int
    /// 받아 둔 파일·사진 (장 번호별)
    @State private var urls: [Int: URL] = [:]
    @State private var images: [Int: UIImage] = [:]
    @State private var failed: Set<Int> = []

    init(item: GalleryItem) {
        self.item = item
        _index = State(initialValue: item.index)
        _total = State(initialValue: 1)
    }

    var body: some View {
        ZStack(alignment: .top) {
            CraftTheme.viewerBg.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(0..<total, id: \.self) { i in
                    page(i).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea(edges: .bottom)
            // 큰 사진은 지금 장과 양옆만 메모리에 둔다 (여러 장 묶음을 넘겨도 메모리가 쌓이지 않게)
            .onChange(of: index) { _, now in
                for key in images.keys where abs(key - now) > 1 { images[key] = nil }
            }
            topBar
        }
        .deskToastHost(bottomPadding: 40)
        .task {
            total = max(1, store.attachments.expectedCount(item.entry))
            // 장수를 모르는 여러 장 사진은 끝까지 받아 본 뒤 센다
            if item.entry.type == "multi_photo" && item.entry.attachmentCount == 0,
               let all = try? await store.attachments.files(chatId: item.chatId, entry: item.entry) {
                total = max(1, all.count)
            }
        }
    }

    private func page(_ i: Int) -> some View {
        Group {
            if let image = images[i] {
                ZoomableImage(image: image)
            } else if failed.contains(i) {
                Text("사진을 열 수 없어요")
                    .font(.system(size: 14))
                    .foregroundColor(CraftTheme.viewerText.opacity(0.8))
            } else {
                ProgressView().tint(CraftTheme.viewerText).controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 지금 장과 양옆에 들어올 때 읽는다 (멀어져서 비운 장도 돌아오면 다시 읽음)
        .task(id: abs(i - index) <= 1) {
            if abs(i - index) <= 1 { await load(i) }
        }
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if total > 1 {
                    Text("\(index + 1) / \(total)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(CraftTheme.viewerText)
                }
                Text(urls[index]?.lastPathComponent ?? item.entry.mediaTitle)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.viewerText.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(CraftTheme.viewerText)
                        .frame(width: 36, height: 36)
                        .background(CraftTheme.viewerButtonBg, in: Circle())
                }
                .accessibilityLabel("닫기")
            }
            HStack(spacing: 8) {
                if let url = urls[index] {
                    ShareLink(item: url) { barLabel("공유", symbol: "square.and.arrow.up") }
                }
                Button { Task { await saveToPhotos() } } label: { barLabel("사진 저장", symbol: "square.and.arrow.down") }
                    .disabled(urls[index] == nil)
                Button { copyImage() } label: { barLabel("사진복사", symbol: "doc.on.doc") }
                    .disabled(images[index] == nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(
            LinearGradient(colors: [CraftTheme.viewerBg.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    private func barLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text(title).font(.system(size: 12.5, weight: .semibold))
        }
        .foregroundColor(CraftTheme.viewerText)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(CraftTheme.viewerButtonBg, in: Capsule())
    }

    private func load(_ i: Int) async {
        guard images[i] == nil else { return }
        failed.remove(i)
        do {
            guard let url = try await store.attachments.file(chatId: item.chatId, entry: item.entry, index: i) else {
                failed.insert(i)
                return
            }
            urls[i] = url
            if let image = await store.attachments.fullImage(url) { images[i] = image } else { failed.insert(i) }
        } catch {
            failed.insert(i)
        }
    }

    private func copyImage() {
        guard let image = images[index] else { return }
        UIPasteboard.general.image = image
        store.showToast("사진을 복사했어요")
    }

    /// 사진 앱에 원본 파일 그대로 추가 (추가 전용 권한)
    private func saveToPhotos() async {
        guard let url = urls[index] else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            store.showToast("사진 앱 접근을 허용해 주세요 (설정 → 인박스 → 사진)", style: .error)
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
            }
            store.showToast("사진 앱에 저장했어요")
        } catch {
            store.showToast("사진을 저장하지 못했어요", style: .error)
        }
    }
}

/// 핀치·두 번 탭 확대 (UIScrollView). 페이지 넘김과 확대 뒤 이동이 서로 싸우지 않는다
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.bouncesZoom = true
        scroll.backgroundColor = .clear
        scroll.delegate = context.coordinator
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.frame = scroll.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            scroll.setZoomScale(1, animated: false)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        /// 두 번 탭: 확대돼 있으면 원래대로, 아니면 누른 곳을 2배로
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, let imageView else { return }
            if scroll.zoomScale > 1 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 2, height: scroll.bounds.height / 2)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}
