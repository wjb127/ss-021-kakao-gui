import SwiftUI

/// 대화·메일 화면 오른쪽 아래의 '최신 메시지로 이동' 버튼. 말풍선 화면과 메일 화면이 같이 쓴다
struct ScrollToBottomButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(CraftTheme.textPrimary)
                .frame(width: 32, height: 32)
                .background(CraftTheme.surfaceElevated, in: Circle())
                .overlay(Circle().stroke(CraftTheme.borderStrong, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .help("최신 메시지로 이동")
        .padding(14)
    }
}
