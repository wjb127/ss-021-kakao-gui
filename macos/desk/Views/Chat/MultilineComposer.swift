import SwiftUI
import AppKit

struct DeskComposerBar: View {
    @ObservedObject var inbox: InboxStore
    let room: Room

    @State private var draft = ""
    @State private var confirming = false
    @State private var busy = false
    @State private var sendError = ""
    @State private var editorHeight: CGFloat = 38

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !sendError.isEmpty {
                Text(sendError)
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.badgeRed)
                    .textSelection(.enabled)
                    .padding(.horizontal, 4)
            }

            VStack(spacing: 6) {
                ZStack(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("\(room.safeName)에게 답변 입력… (⌘↵ 전송 · ↵ 줄바꿈)")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                            .padding(.top, 6)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }

                    MultilineTextInput(
                        text: $draft,
                        height: $editorHeight,
                        disabled: busy
                    ) {
                        if !busy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            confirming = true
                        }
                    }
                    .frame(height: editorHeight)
                }

                HStack(spacing: 6) {
                    // 어느 채널로 보내는지 (지금 작성창은 카카오톡 방에만 뜬다)
                    ChannelBadge(channel: .kakao, size: 15)
                    Text("카카오톡으로 보냄")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Text("·")
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                    Text("macOS 접근성 안전 발송 활성 · 발송 전 확인창 표시")
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                    Spacer()
                    Button("보내기 ⌘↵") {
                        confirming = true
                    }
                    .buttonStyle(CraftPrimaryButtonStyle())
                    .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 11))
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .stroke(CraftTheme.borderStrong, lineWidth: 1)
            )
            .shadow(color: Color(hex: 0x18221C, alpha: 0.04), radius: 2, y: 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(CraftTheme.chatBg)
        .overlay(alignment: .top) {
            Rectangle().fill(CraftTheme.border).frame(height: 1)
        }
        .onChange(of: inbox.composerInsertText) { inserted in
            guard let inserted, !inserted.isEmpty else { return }
            draft = inserted
            inbox.composerInsertText = nil
        }
        .alert("이 대화방에 보낼까요?", isPresented: $confirming) {
            Button("취소", role: .cancel) {}
            Button("보내기") {
                let textToSend = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !textToSend.isEmpty else { return }
                Task {
                    sendError = ""
                    busy = true
                    defer { busy = false }
                    do {
                        try await inbox.sendMessage(roomId: room.id, text: textToSend)
                        draft = ""
                        editorHeight = 38
                    } catch {
                        sendError = error.localizedDescription
                    }
                }
            }
        } message: {
            Text("\(room.safeName)\n\n\(draft)")
        }
    }
}

private struct MultilineTextInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var disabled: Bool
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true

        let textView = ComposerTextView()
        textView.delegate = context.coordinator
        textView.onSubmit = onSubmit
        textView.isEditable = !disabled
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textColor = NSColor(CraftTheme.textPrimary)
        textView.textContainerInset = NSSize(width: 2, height: 5)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? ComposerTextView else { return }
        textView.onSubmit = onSubmit
        textView.isEditable = !disabled
        if textView.string != text && !textView.hasMarkedText() {
            textView.string = text
            context.coordinator.recalculateHeight(textView)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MultilineTextInput

        init(_ parent: MultilineTextInput) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if !textView.hasMarkedText() {
                parent.text = textView.string
            }
            recalculateHeight(textView)
        }

        func recalculateHeight(_ textView: NSTextView) {
            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return }
            layoutManager.ensureLayout(for: textContainer)
            let usedRect = layoutManager.usedRect(for: textContainer)
            let next = min(max(usedRect.height + 12, 38), 110)
            if abs(parent.height - next) > 1 {
                DispatchQueue.main.async {
                    self.parent.height = next
                }
            }
        }
    }
}

private final class ComposerTextView: NSTextView {
    var onSubmit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(),
           (event.keyCode == 36 || event.keyCode == 76),
           event.modifierFlags.contains(.command) {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}
