import SwiftUI
import AppKit

// 사진 크게 보기: 말풍선 사진을 누르면 창 위에 검은 배경으로 띄운다.
// 예전에는 macOS 훑어보기(Quick Look) 창을 띄웠는데, 창이 앱 응답 체인에 안 붙어 사진 대신 엉뚱한 표시가 나왔다.

struct PhotoViewerState: Equatable {
    let files: [URL]
    var index: Int
}

struct PhotoViewerOverlay: View {
    @ObservedObject var inbox: InboxStore
    let state: PhotoViewerState

    @State private var image: NSImage?
    @State private var failed = false
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var keyMonitor: Any?

    private var current: URL { state.files[min(max(0, state.index), state.files.count - 1)] }

    var body: some View {
        ZStack {
            Color.black.opacity(0.88)
                .contentShape(Rectangle())
                .onTapGesture { close() }

            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .scaleEffect(zoom)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in zoom = max(1, min(5, lastZoom * value)) }
                                .onEnded { _ in lastZoom = zoom }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeOut(duration: 0.18)) { zoom = zoom > 1 ? 1 : 2 }
                            lastZoom = zoom
                        }
                        .help("두 번 클릭하면 2배로 확대")
                } else if failed {
                    Text("사진을 열 수 없어요")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.8))
                } else {
                    ProgressView()
                        .controlSize(.large)
                }
            }
            .padding(.horizontal, 72)
            .padding(.top, 58)
            .padding(.bottom, 28)

            VStack {
                topBar
                Spacer()
            }

            if state.files.count > 1 {
                HStack {
                    arrow(-1, symbol: "chevron.left")
                    Spacer()
                    arrow(1, symbol: "chevron.right")
                }
                .padding(.horizontal, 16)
            }
        }
        .task(id: current) { await load() }
        .onAppear(perform: installKeys)
        .onDisappear(perform: removeKeys)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            if state.files.count > 1 {
                Text("\(state.index + 1) / \(state.files.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
            }
            Text(current.lastPathComponent)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            barButton("사진복사", symbol: "doc.on.doc") {
                do {
                    try DownloadedMedia.copyImages([current], to: .general)
                    inbox.showToast("사진을 복사했어요")
                } catch {
                    inbox.showToast("사진을 복사하지 못했어요", style: .error)
                }
            }
            barButton("폴더에서 보기", symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([current])
            }
            barButton("기본 앱으로 열기", symbol: "arrow.up.forward.app") {
                NSWorkspace.shared.open(current)
            }
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .help("닫기 (Esc)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
        )
    }

    private func barButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Color.white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func arrow(_ step: Int, symbol: String) -> some View {
        Button { move(step) } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .help(step < 0 ? "이전 사진 (←)" : "다음 사진 (→)")
    }

    private func move(_ step: Int) {
        guard var next = inbox.photoViewer, next.files.count > 1 else { return }
        next.index = (next.index + step + next.files.count) % next.files.count
        zoom = 1
        lastZoom = 1
        inbox.photoViewer = next
    }

    private func close() {
        inbox.photoViewer = nil
    }

    private func load() async {
        image = nil
        failed = false
        let url = current
        // 파일 읽기는 메인 스레드에서 하지 않는다 (다운로드 폴더 권한 확인창이 뜨면 앱이 멈춘다)
        let loaded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            NSImage(contentsOf: url)
        }.value
        guard url == current else { return }
        if let loaded { image = loaded } else { failed = true }
    }

    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 53: close(); return nil       // Esc
            case 123: move(-1); return nil     // ←
            case 124: move(1); return nil      // →
            default: return event
            }
        }
    }

    private func removeKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}
