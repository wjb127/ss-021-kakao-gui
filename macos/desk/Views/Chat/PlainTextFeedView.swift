import SwiftUI
import AppKit

struct PlainTextFeedView: View {
    let room: Room
    let entries: [Entry]
    let onExitTextMode: () -> Void

    private var formattedText: String {
        if entries.isEmpty {
            return "표시할 메시지가 없습니다."
        }
        let lines = entries.map { entry -> String in
            let ts = entry.timestamp.prefix(16).replacingOccurrences(of: "T", with: " ")
            let sender = entry.is_from_me ? "나" : (entry.sender_name ?? "상대")
            let deleted = entry.is_deleted == true ? " (삭제됨, 원문 보존)" : ""
            let edited = entry.is_edited == true ? " (수정됨)" : ""
            let body = entry.text.isEmpty ? "[\(entry.mediaLabel)]" : entry.text
            let mediaNote: String
            if let path = entry.localFilePath, !path.isEmpty {
                mediaNote = " [다운로드됨: \(path)]"
            } else if entry.hasMedia {
                mediaNote = " [미다운로드: \(entry.mediaTitle)]"
            } else {
                mediaNote = ""
            }
            return "[\(ts)] \(sender)\(deleted)\(edited): \(body)\(mediaNote)"
        }
        return lines.joined(separator: "\n\n") + "\n\n# chat_id: \(room.id) · \(entries.count)건"
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("텍스트 모드 · 마우스로 자유롭게 드래그해 원하는 구간만 복사하세요", systemImage: "doc.text")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(CraftTheme.badgeAmberText)
                Spacer()
                Button("말풍선으로 복귀 (⌘T)") {
                    onExitTextMode()
                }
                .buttonStyle(CraftSecondaryButtonStyle(compact: true))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(CraftTheme.badgeAmberBg, in: RoundedRectangle(cornerRadius: 8))

            SelectableTextCanvas(text: formattedText)
                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(CraftTheme.border, lineWidth: 1)
                )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(CraftTheme.chatBg)
    }
}

private struct SelectableTextCanvas: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let textView = NSTextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = NSColor(CraftTheme.textPrimary)
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text {
            textView.string = text
            DispatchQueue.main.async { [weak scroll, weak textView] in
                guard let scroll, let textView else { return }
                if let tlm = textView.textLayoutManager {
                    tlm.ensureLayout(for: tlm.documentRange)
                    let usage = tlm.usageBoundsForTextContainer
                    let targetHeight = max(
                        scroll.contentSize.height,
                        ceil(usage.maxY) + textView.textContainerInset.height * 2
                    )
                    textView.setFrameSize(NSSize(width: max(scroll.contentSize.width, 1), height: targetHeight))
                }
                textView.layoutSubtreeIfNeeded()
                let maxY = max(0, textView.bounds.height - scroll.contentSize.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: maxY))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }
}
