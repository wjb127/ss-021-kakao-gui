import SwiftUI

/// 데스크(macos/desk/Theme/CraftTheme.swift) 테마 이식. 아이폰의 모든 색은 여기서만 정의한다
enum CraftTheme {
    // 바탕
    static let windowBg = Color(hex: 0xFAF9F5)
    static let titlebarBg = Color(hex: 0xF4F2EB)
    static let sidebarBg = Color(hex: 0xF3F2EC)
    static let chatBg = Color(hex: 0xFAF9F5)
    static let inspectorBg = Color(hex: 0xF6F5F0)
    static let surfaceElevated = Color.white
    static let surfaceMuted = Color(hex: 0xECEAE1)
    static let surfaceHover = Color(hex: 0x1E3A2F).opacity(0.055)
    static let surfaceActive = Color(hex: 0xE4ECE4)
    static let boardColBg = Color(hex: 0xF0EFE8)

    // 테두리
    static let border = Color(hex: 0xE4E2D9)
    static let borderStrong = Color(hex: 0xD2CFC2)

    // 글자
    static let textPrimary = Color(hex: 0x1B231F)
    static let textSecondary = Color(hex: 0x5C6660)
    static let textMuted = Color(hex: 0x8C948F)

    // 강조색 (진한 초록)
    static let accent = Color(hex: 0x1E3A2F)
    static let accentHover = Color(hex: 0x162B22)
    static let accentSoft = Color(hex: 0x1E3A2F).opacity(0.10)

    // 말풍선
    static let bubbleIn = Color.white
    static let bubbleInBorder = Color(hex: 0xE4E2D9)
    static let bubbleOut = Color(hex: 0xDCEAD7)
    static let bubbleOutText = Color(hex: 0x182920)
    static let bubbleOutBorder = Color(hex: 0xC9DCC3)
    static let highlight = Color(hex: 0xF59E0B)

    // 배지
    static let badgeGreenBg = Color(hex: 0xE5F3EA)
    static let badgeGreenText = Color(hex: 0x1B6B3A)
    static let badgeAmberBg = Color(hex: 0xFEF3C7)
    static let badgeAmberText = Color(hex: 0x92400E)
    static let badgeBlueBg = Color(hex: 0xE6EEF9)
    static let badgeBlueText = Color(hex: 0x1D4ED8)
    static let badgeRed = Color(hex: 0xDC2626)

    // 오류 띠 (데스크 MainWindowView 오류 띠 배경)
    static let issueBg = Color(hex: 0xFEE2E2)

    static let cardShadow = Color(hex: 0x18221C, alpha: 0.04)

    // 하단 토스트 (데스크 DeskToast)
    static let toastBg = Color(hex: 0x1B231F, alpha: 0.94)
    static let toastSuccess = Color(hex: 0x4ADE80)
    static let toastError = Color(hex: 0xF87171)
    static let toastText = Color.white
    static let toastInfo = Color.white.opacity(0.85)
    static let toastBorder = Color.white.opacity(0.08)
    static let toastShadow = Color.black.opacity(0.18)
    static let toastShadowNear = Color.black.opacity(0.08)

    // 메일 카드 검색 강조 테두리 (데스크 MailCardView)
    static let mailHighlight = Color(hex: 0xF2C94C)

    // 사진 크게 보기 (검은 바탕 위 흰 글자·버튼)
    static let viewerBg = Color.black
    static let viewerText = Color.white
    static let viewerButtonBg = Color.white.opacity(0.14)
    static let photoOverlay = Color.black.opacity(0.45)

    // 따뜻한 파스텔 아바타 쌍 (배경, 글자)
    static let avatarTones: [(bg: Color, fg: Color)] = [
        (Color(hex: 0xDCE8D5), Color(hex: 0x1E3A2F)),
        (Color(hex: 0xE5DDF5), Color(hex: 0x4C1D95)),
        (Color(hex: 0xD7EAEB), Color(hex: 0x115E59)),
        (Color(hex: 0xDBEAFE), Color(hex: 0x1E40AF)),
        (Color(hex: 0xFDE8CC), Color(hex: 0x9A3412)),
        (Color(hex: 0xF3D9E0), Color(hex: 0x9D174D)),
    ]

    static func avatarTone(for id: String) -> (bg: Color, fg: Color) {
        let sum = id.utf8.reduce(0) { $0 + Int($1) }
        return avatarTones[sum % avatarTones.count]
    }

    /// 단계 색: 설정에서 바꾼 색(이 기기에만 저장), 없으면 기본색. 쓰는 화면은 StageColors.shared 를 관찰해야 바로 바뀐다
    static func stageColor(_ stage: Stage) -> Color { Color(hex: StageColors.shared.hex(for: stage)) }
    static func stageColor(hex: UInt32) -> Color { Color(hex: hex) }

    // 서버 상태 점 (데스크 상단 캡슐: 연결 초록, 그 밖 주황)
    static let serverOk = Color(hex: 0x22C55E)
    static let serverWarn = Color(hex: 0xF59E0B)

    /// 외부 알림 묶음 채널 색 (데스크 ExternalThread.channelColor)
    static func externalChannelColor(_ channel: String) -> Color {
        switch channel {
        case "kmong": return Color(hex: 0xD97706)
        case "soomgo": return Color(hex: 0x0D9488)
        default: return textSecondary
        }
    }

    /// 채널 배지 바탕색 (데스크 MessageChannel.color)
    static func channelColor(_ channel: MessageChannel) -> Color {
        switch channel {
        case .all: return Color(red: 0.29, green: 0.32, blue: 0.30)
        case .kakao: return Color(red: 0.95, green: 0.77, blue: 0.0)
        case .sms: return Color(red: 0.20, green: 0.66, blue: 0.33)
        case .telegram: return Color(red: 0.16, green: 0.64, blue: 0.88)
        case .mail: return Color(red: 0.54, green: 0.36, blue: 0.84)
        case .kmong: return Color(red: 0.11, green: 0.12, blue: 0.17)
        case .external: return Color(red: 0.88, green: 0.44, blue: 0.23)
        }
    }

    /// 채널 배지 글자색 (카톡만 짙은 갈색)
    static func channelTextColor(_ channel: MessageChannel) -> Color {
        channel == .kakao ? Color(red: 0.23, green: 0.18, blue: 0.0) : (channel == .kmong ? Color(red: 1.0, green: 0.83, blue: 0.0) : .white)
    }

    /// 방 목록 분류 배지 바탕 (흰 글자)
    static func categorySolid(_ category: String?) -> Color {
        switch category {
        case "client": return badgeBlueText
        case "casual": return badgeGreenText
        default: return textMuted
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - 버튼·카드 스타일 (데스크와 같은 모양, 터치용으로 최소 높이만 키움)

struct CraftPrimaryButtonStyle: ButtonStyle {
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, compact ? 10 : 14)
            .frame(minHeight: compact ? 32 : 40)
            .background(
                configuration.isPressed ? CraftTheme.accentHover : CraftTheme.accent,
                in: RoundedRectangle(cornerRadius: compact ? 7 : 9)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.92 : 1) : 0.45)
    }
}

struct CraftSecondaryButtonStyle: ButtonStyle {
    var compact: Bool = false
    var active: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundColor(active ? Color(hex: 0x1F2937) : CraftTheme.textPrimary)
            .padding(.horizontal, compact ? 9 : 12)
            .frame(minHeight: compact ? 32 : 36)
            .background(
                active ? CraftTheme.highlight : (configuration.isPressed ? CraftTheme.surfaceMuted : CraftTheme.surfaceElevated),
                in: RoundedRectangle(cornerRadius: compact ? 6 : 7)
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 6 : 7)
                    .stroke(active ? Color(hex: 0xD97706) : CraftTheme.border, lineWidth: 1)
            )
    }
}

struct CraftChipButtonStyle: ButtonStyle {
    var selected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: selected ? .semibold : .medium))
            .foregroundColor(selected ? CraftTheme.accent : CraftTheme.textSecondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(
                selected ? CraftTheme.accentSoft : CraftTheme.surfaceElevated,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(selected ? CraftTheme.accent : CraftTheme.border, lineWidth: 1)
            )
    }
}

struct CraftIconButtonStyle: ButtonStyle {
    var active: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(active ? CraftTheme.accent : CraftTheme.textSecondary)
            .frame(width: 36, height: 36)
            .background(
                active ? CraftTheme.accentSoft : (configuration.isPressed ? CraftTheme.surfaceHover : .clear),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
    }
}

struct CraftCardModifier: ViewModifier {
    var padding: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(CraftTheme.border, lineWidth: 1))
            .shadow(color: CraftTheme.cardShadow, radius: 2, y: 1)
    }
}

extension View {
    func craftCard(padding: CGFloat = 12) -> some View {
        modifier(CraftCardModifier(padding: padding))
    }
}

/// 데스크 로고 (Assets 의 DeskMark)
struct DeskMarkImage: View {
    var size: CGFloat = 22
    var cornerRadius: CGFloat = 5

    var body: some View {
        Image("DeskMark")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }
}

/// 채널 글자 배지 (데스크 ChannelBadge). 크기: 목록 16, 대화창 머리 20, 작성창 15
struct ChannelBadge: View {
    let channel: MessageChannel
    var size: CGFloat = 16

    var body: some View {
        Text(channel.letter)
            .font(.system(size: size * 0.52, weight: .heavy))
            .foregroundColor(CraftTheme.channelTextColor(channel))
            .frame(width: size, height: size)
            .background(CraftTheme.channelColor(channel), in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityLabel(channel.title)
    }
}

/// 안 읽음 캡슐 (빨강, 99+)
struct UnreadCapsule: View {
    let count: Int

    var body: some View {
        Text(RoomFilterOptions.unreadText(count))
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .fixedSize()
            .background(CraftTheme.badgeRed, in: Capsule())
    }
}

/// 서버·연결 오류를 화면 위에 한 줄로 보여준다 (서버 메시지 그대로, 데스크 오류 띠 색)
struct IssueBanner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .lineLimit(1)
            .foregroundStyle(CraftTheme.badgeRed)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(CraftTheme.issueBg)
    }
}
