import SwiftUI

/// Semantic colour tokens, mirroring Android's `AirmedyColors`. Feature views
/// read these from the environment instead of introducing raw colours.
struct AirmedyColors: Equatable, Sendable {
    var background: Color
    var playerBackdrop: Color
    var card: Color
    var glass: Color
    var glassOpaque: Color
    var glassElevated: Color
    var sliderInactive: Color
    var buttonSecondary: Color
    var textFieldClear: Color
    var borderGlass: Color
    var textMain: Color
    var textMuted: Color
    var primary: Color
    var onPrimary: Color
    var foregroundSubtle: Color
    var success: Color
    var navigationActive: Color
    // Audio quality badge accents mirror the desktop quality palette.
    var qualityHiRes = Color(hex: 0xF59E0B)
    var qualityDsd = Color(hex: 0xE879F9)
    var qualityDsdSurface = Color(hex: 0xD946EF)

    /// Primary is fixed across every theme.
    static let primaryColor = Color(hex: 0xE11D48)

    enum SettingsIconTint {
        // These samples come from Display P3 screenshots of iOS Settings.
        static let appearance = Color(hex: 0x6258F0, in: .displayP3)
        static let sync = Color(hex: 0x3B87F4, in: .displayP3)
        static let playback = Color(hex: 0xEA465B, in: .displayP3)
        static let integration = Color(hex: 0x67C669, in: .displayP3)
        static let about = Color(hex: 0x939498, in: .displayP3)
        static let lastFm = Color(hex: 0xEA4D47, in: .displayP3)
    }

    static let light = AirmedyColors(
        background: Color(hex: 0xF4F4F5),
        playerBackdrop: Color(hex: 0x18181B),
        card: .white,
        glass: .white.opacity(0.4),
        glassOpaque: .white,
        glassElevated: .white.opacity(0.9),
        // The fullscreen player sits over artwork, so this stays translucent.
        sliderInactive: .white.opacity(0.1),
        buttonSecondary: Color(hex: 0xE4E4E7),
        textFieldClear: Color(hex: 0xD4D4D8),
        borderGlass: .black.opacity(0.1),
        textMain: Color(hex: 0x0A0A0A),
        textMuted: Color(hex: 0x52525B),
        primary: primaryColor,
        onPrimary: .white,
        foregroundSubtle: .white.opacity(0.46),
        success: Color(hex: 0x16A34A),
        navigationActive: .black.opacity(0.08)
    )

    static let dark = AirmedyColors(
        background: Color(hex: 0x18181B),
        playerBackdrop: Color(hex: 0x0A0A0A),
        card: Color(hex: 0x27272A),
        glass: Color(hex: 0x232326).opacity(0.4),
        glassOpaque: Color(hex: 0x232326),
        glassElevated: Color(hex: 0x37373C).opacity(0.4),
        sliderInactive: .white.opacity(0.1),
        buttonSecondary: Color(hex: 0x52525B),
        textFieldClear: Color(hex: 0x3F3F46),
        borderGlass: .white.opacity(0.1),
        textMain: .white,
        textMuted: Color(hex: 0xA1A1AA),
        primary: primaryColor,
        onPrimary: .white,
        foregroundSubtle: .white.opacity(0.46),
        success: Color(hex: 0x4ADE80),
        navigationActive: .black.opacity(0.4)
    )

    /// Dark foregrounds with pure black backgrounds and darker surfaces.
    static let oled: AirmedyColors = {
        var colors = dark
        colors.background = .black
        colors.playerBackdrop = .black
        colors.card = Color(hex: 0x191919)
        colors.glass = Color(hex: 0x191919).opacity(0.4)
        colors.glassOpaque = Color(hex: 0x191919)
        colors.glassElevated = Color(hex: 0x2D2D2D).opacity(0.4)
        colors.buttonSecondary = Color(hex: 0x2D2D2D)
        colors.textFieldClear = Color(hex: 0x2D2D2D)
        return colors
    }()
}

extension Color {
    /// An opaque colour from a `0xRRGGBB` literal, in sRGB by default.
    init(hex: UInt32, in colorSpace: RGBColorSpace = .sRGB) {
        self.init(
            colorSpace,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension EnvironmentValues {
    @Entry var airmedyColors: AirmedyColors = .light
}
