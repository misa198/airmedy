import AppKit
import SwiftUI

struct ThemePalette: Equatable {
    let theme: AppTheme
    // Carried explicitly because `.accentColor(_:)` does not reach popover/sheet windows.
    var accent: Color = .accentColor
    var accentForeground: Color = .white

    private func color(_ hex: String) -> Color { ThemeColor(hex)!.color }

    var background: Color {
        color(theme == .light ? "#F4F4F5" : theme == .black ? "#0A0A0A" : "#18181B")
    }
    // Opaque equivalents of the desktop glass surfaces also support Reduce Transparency.
    var surface: Color {
        color(theme == .light ? "#FCFCFC" : theme == .black ? "#131313" : "#1F1F22")
    }
    var text: Color { color(theme == .light ? "#0A0A0A" : "#FFFFFF") }
    var muted: Color { color(theme == .light ? "#52525B" : "#A1A1AA") }
    var warning: Color { color(theme == .light ? "#92400E" : "#FBBF24") }
    /// Desktop `--status-online`, used for connected mobile devices.
    var online: Color { color(theme == .light ? "#15803D" : "#4ADE80") }
    var separator: Color { text.opacity(0.1) }
}

private struct ThemePaletteKey: EnvironmentKey {
    static let defaultValue = ThemePalette(theme: .light)
}

extension EnvironmentValues {
    var themePalette: ThemePalette {
        get { self[ThemePaletteKey.self] }
        set { self[ThemePaletteKey.self] = newValue }
    }
}

struct AppAppearance: ViewModifier {
    let appearance: AppearanceState
    @State private var systemAppearance = NSApp.effectiveAppearance

    func body(content: Content) -> some View {
        let systemScheme: ColorScheme = systemAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        let palette = ThemePalette(theme: appearance.theme.resolved(for: systemScheme),
                                   accent: appearance.primary.color,
                                   accentForeground: appearance.primary.foreground)
        content
            .environment(\.themePalette, palette)
            .environment(\.locale, Locale(identifier: appearance.language.rawValue))
            .environment(appearance)
            .foregroundStyle(palette.text)
            .tint(appearance.primary.color)
            .accentColor(appearance.primary.color)
            .background(palette.background)
            // System still needs an explicit scheme so Liquid Glass updates after a forced theme.
            .preferredColorScheme(palette.theme.colorScheme)
            .onReceive(NSApp.publisher(for: \.effectiveAppearance)) { systemAppearance = $0 }
    }
}
