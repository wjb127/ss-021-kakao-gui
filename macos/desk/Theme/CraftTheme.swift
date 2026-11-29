import SwiftUI
import AppKit

enum CraftTheme {
    // Surfaces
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

    // Borders
    static let border = Color(hex: 0xE4E2D9)
    static let borderStrong = Color(hex: 0xD2CFC2)

    // Text
    static let textPrimary = Color(hex: 0x1B231F)
    static let textSecondary = Color(hex: 0x5C6660)
    static let textMuted = Color(hex: 0x8C948F)

    // Brand Accent (Forest Green)
    static let accent = Color(hex: 0x1E3A2F)
    static let accentHover = Color(hex: 0x162B22)
    static let accentSoft = Color(hex: 0x1E3A2F).opacity(0.10)

    // Message Bubbles
    static let bubbleIn = Color.white
    static let bubbleInBorder = Color(hex: 0xE4E2D9)
    static let bubbleOut = Color(hex: 0xDCEAD7)
    static let bubbleOutText = Color(hex: 0x182920)
    static let bubbleOutBorder = Color(hex: 0xC9DCC3)

    // Badges & Pills
    static let badgeGreenBg = Color(hex: 0xE5F3EA)
    static let badgeGreenText = Color(hex: 0x1B6B3A)
    static let badgeAmberBg = Color(hex: 0xFEF3C7)
    static let badgeAmberText = Color(hex: 0x92400E)
    static let badgeBlueBg = Color(hex: 0xE6EEF9)
    static let badgeBlueText = Color(hex: 0x1D4ED8)
    static let badgeRed = Color(hex: 0xDC2626)

    // Warm Pastel Avatar Pairs (background, foreground)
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
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Custom Craft Paper Styles

struct CraftPrimaryButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11 : 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, compact ? 9 : 12)
            .frame(height: compact ? 24 : 28)
            .background(
                configuration.isPressed ? CraftTheme.accentHover : CraftTheme.accent,
                in: RoundedRectangle(cornerRadius: compact ? 6 : 7)
            )
            .opacity(configuration.isPressed ? 0.92 : 1)
    }
}

struct CraftSecondaryButtonStyle: ButtonStyle {
    var compact: Bool = false
    var active: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
            .foregroundColor(active ? Color(hex: 0x1F2937) : CraftTheme.textPrimary)
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: compact ? 24 : 26)
            .background(
                active ? Color(hex: 0xF59E0B) : (configuration.isPressed ? CraftTheme.surfaceMuted : CraftTheme.surfaceElevated),
                in: RoundedRectangle(cornerRadius: compact ? 5 : 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 5 : 6)
                    .stroke(active ? Color(hex: 0xD97706) : CraftTheme.border, lineWidth: 1)
            )
    }
}

struct CraftChipButtonStyle: ButtonStyle {
    var selected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
            .foregroundColor(selected ? CraftTheme.accent : CraftTheme.textSecondary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                selected ? CraftTheme.accentSoft : CraftTheme.surfaceElevated,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(selected ? CraftTheme.accent : CraftTheme.border, lineWidth: 1)
            )
    }
}

struct CraftIconButtonStyle: ButtonStyle {
    var active: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(active ? CraftTheme.accent : CraftTheme.textSecondary)
            .frame(width: 28, height: 28)
            .background(
                active ? CraftTheme.accentSoft : (configuration.isPressed ? CraftTheme.surfaceHover : .clear),
                in: RoundedRectangle(cornerRadius: 7)
            )
    }
}

struct CraftCardModifier: ViewModifier {
    var padding: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(CraftTheme.border, lineWidth: 1)
            )
            .shadow(color: Color(hex: 0x18221C, alpha: 0.04), radius: 2, y: 1)
    }
}

extension View {
    func craftCard(padding: CGFloat = 12) -> some View {
        modifier(CraftCardModifier(padding: padding))
    }
}

struct DeskMarkImage: View {
    var size: CGFloat = 22
    var cornerRadius: CGFloat = 5

    var body: some View {
        if let url = Bundle.main.url(forResource: "DeskMark", withExtension: "png"),
           let nsImage = NSImage(contentsOf: url) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            Text("K")
                .font(.system(size: size * 0.55, weight: .bold))
                .foregroundColor(.white)
                .frame(width: size, height: size)
                .background(CraftTheme.accent, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}
