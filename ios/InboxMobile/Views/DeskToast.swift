import SwiftUI

/// 하단 알림 (데스크 MainWindowView DeskToast 와 같은 모양: 진한 바탕 + 상태 원 + 흰 글자)
struct DeskToast: View {
    let message: String
    let style: ToastStyle

    private var tint: Color {
        switch style {
        case .success: return CraftTheme.toastSuccess
        case .error: return CraftTheme.toastError
        case .loading, .info: return CraftTheme.toastInfo
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 26, height: 26)
                switch style {
                case .loading:
                    ProgressView()
                        .controlSize(.small)
                        .tint(CraftTheme.toastText)
                        .scaleEffect(0.8)
                case .success:
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(tint)
                case .error:
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(tint)
                case .info:
                    Image(systemName: "info")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(tint)
                }
            }
            Text(message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(CraftTheme.toastText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .animation(nil, value: message)
        }
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(CraftTheme.toastBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(CraftTheme.toastBorder, lineWidth: 1)
        )
        .shadow(color: CraftTheme.toastShadow, radius: 14, y: 6)
        .shadow(color: CraftTheme.toastShadowNear, radius: 2, y: 1)
        .accessibilityElement(children: .combine)
    }
}

/// 화면 아래쪽에 store.toast 를 띄운다. 전체 화면 덮개(사진 보기·시트)는 자기 위에 다시 붙인다
struct ToastHost: ViewModifier {
    @EnvironmentObject var store: MobileStore
    /// 작성창·탭 막대 위로 띄울 여백
    var bottomPadding: CGFloat = 90

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = store.toast {
                DeskToast(message: toast.message, style: toast.style)
                    .padding(.horizontal, 16)
                    .padding(.bottom, bottomPadding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { store.hideToast() }
                    .allowsHitTesting(true)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.toast)
    }
}

extension View {
    func deskToastHost(bottomPadding: CGFloat = 90) -> some View {
        modifier(ToastHost(bottomPadding: bottomPadding))
    }
}
