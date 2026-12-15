import SwiftUI
import UIKit

/// 텍스트 모드 (데스크 PlainTextFeedView): 전체 대화를 선택 가능한 평문으로. 형식은 ChatText.plain
struct PlainTextFeedView: View {
    let chatId: String
    let entries: [Entry]
    let onExitTextMode: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Label("텍스트 모드 · 길게 눌러 원하는 구간만 선택해 복사하세요", systemImage: "doc.text")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(CraftTheme.badgeAmberText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("말풍선으로 복귀", action: onExitTextMode)
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(CraftTheme.badgeAmberBg, in: RoundedRectangle(cornerRadius: 8))

            SelectableTextCanvas(text: ChatText.plain(chatId: chatId, entries: entries))
                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.border, lineWidth: 1))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(CraftTheme.chatBg)
    }
}

/// 고치기는 막고 선택·복사만 되는 글 칸. 글이 바뀌면 맨 아래(최신)로 내린다
private struct SelectableTextCanvas: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = UIColor(CraftTheme.textPrimary)
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.alwaysBounceVertical = true
        view.dataDetectorTypes = []
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard view.text != text else { return }
        view.text = text
        DispatchQueue.main.async {
            view.layoutIfNeeded()
            let bottom = max(0, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
            view.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        }
    }
}
