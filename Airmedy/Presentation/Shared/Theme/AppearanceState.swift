import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark, black

    var id: Self { self }
    var title: String.LocalizationValue {
        switch self {
        case .system: "appearance.system"
        case .light: "appearance.light"
        case .dark: "appearance.dark"
        case .black: "appearance.black"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark, .black: .dark
        }
    }

    func resolved(for system: ColorScheme) -> Self {
        self == .system ? (system == .dark ? .dark : .light) : self
    }
}

struct ThemeColor: Equatable {
    let hex: String
    let rgb: UInt32

    init?(_ value: String) {
        let hex = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard hex.count == 7, hex.first == "#",
              hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let rgb = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.hex = hex
        self.rgb = rgb
    }

    var color: Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, opacity: 1)
    }

    var foreground: Color {
        let red = Double(rgb >> 16), green = Double((rgb >> 8) & 255), blue = Double(rgb & 255)
        return sqrt(0.299 * red * red + 0.587 * green * green + 0.114 * blue * blue) >= 165
            ? ThemeColor("#18181B")!.color : .white
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case en, zh, vi, ja, ko, de, fr, es, pt, it, ru, th
    var id: Self { self }
    var title: String {
        switch self {
        case .en: "English"
        case .zh: "中文"
        case .vi: "Tiếng Việt"
        case .ja: "日本語"
        case .ko: "한국어"
        case .de: "Deutsch"
        case .fr: "Français"
        case .es: "Español"
        case .pt: "Português"
        case .it: "Italiano"
        case .ru: "Русский"
        case .th: "ไทย"
        }
    }
}

enum FullscreenArtworkMode: String, CaseIterable {
    case square, vinyl

    var title: String.LocalizationValue {
        switch self {
        case .square: "settings.playback.fullscreen_artwork.square"
        case .vinyl: "settings.playback.fullscreen_artwork.vinyl"
        }
    }
}

enum ArtworkBackgroundMode: String, CaseIterable, Identifiable {
    case living, solid
    var id: Self { self }
    var title: String.LocalizationValue {
        self == .living ? "settings.playback.fullscreen_background_living" : "settings.playback.fullscreen_background_solid"
    }
}

/// Animation drawn where a background is set to Living artwork.
enum LivingArtworkStyle: String, CaseIterable, Identifiable {
    case mesh, blurred
    var id: Self { self }
    var title: String.LocalizationValue {
        self == .mesh ? "settings.playback.living_style_mesh" : "settings.playback.living_style_blurred"
    }
}

@Observable
final class AppearanceState {
    static let fullscreenArtworkKey = "appearance.fullscreenArtwork"
    static let fullscreenBackgroundKey = "appearance.fullscreenBackground"
    static let lyricsBackgroundKey = "appearance.lyricsBackground"
    static let livingArtworkStyleKey = "appearance.livingArtworkStyle"
    static let fullscreenLyricsGlowKey = "appearance.fullscreenLyricsGlow"
    static let artworkCrossfadeKey = "appearance.fullscreenArtworkCrossfade"
    static let languageKey = "appearance.language"
    static let themeKey = "appearance.theme"
    static let primaryKey = "appearance.primaryColor"
    static let presets = ["#E11D48", "#2563EB", "#7E22CE", "#DB2777", "#EA580C", "#CA8A04", "#15803D"]
    private let preferences: UserDefaults

    var fullscreenArtwork: FullscreenArtworkMode {
        didSet { preferences.set(fullscreenArtwork.rawValue, forKey: Self.fullscreenArtworkKey) }
    }
    var fullscreenBackground: ArtworkBackgroundMode {
        didSet { preferences.set(fullscreenBackground.rawValue, forKey: Self.fullscreenBackgroundKey) }
    }
    var lyricsBackground: ArtworkBackgroundMode {
        didSet { preferences.set(lyricsBackground.rawValue, forKey: Self.lyricsBackgroundKey) }
    }
    /// Shared by the fullscreen and mini player backgrounds.
    var livingArtworkStyle: LivingArtworkStyle {
        didSet { preferences.set(livingArtworkStyle.rawValue, forKey: Self.livingArtworkStyleKey) }
    }
    var fullscreenLyricsGlow: Bool {
        didSet { preferences.set(fullscreenLyricsGlow, forKey: Self.fullscreenLyricsGlowKey) }
    }
    var artworkCrossfade: Bool {
        didSet { preferences.set(artworkCrossfade, forKey: Self.artworkCrossfadeKey) }
    }

    var language: AppLanguage {
        didSet { preferences.set(language.rawValue, forKey: Self.languageKey) }
    }
    var theme: AppTheme {
        didSet { preferences.set(theme.rawValue, forKey: Self.themeKey) }
    }
    private(set) var primary: ThemeColor

    init(preferences: UserDefaults) {
        self.preferences = preferences
        fullscreenLyricsGlow = preferences.object(forKey: Self.fullscreenLyricsGlowKey) as? Bool ?? true
        artworkCrossfade = preferences.object(forKey: Self.artworkCrossfadeKey) as? Bool ?? true
        let legacyKey = "appearance.fullscreenVinyl"
        if let mode = FullscreenArtworkMode(rawValue: preferences.string(forKey: Self.fullscreenArtworkKey) ?? "") {
            fullscreenArtwork = mode
        } else if let showsVinyl = preferences.object(forKey: legacyKey) as? Bool {
            let mode: FullscreenArtworkMode = showsVinyl ? .vinyl : .square
            preferences.set(mode.rawValue, forKey: Self.fullscreenArtworkKey)
            fullscreenArtwork = mode
        } else {
            fullscreenArtwork = .square
        }
        fullscreenBackground = ArtworkBackgroundMode(rawValue: preferences.string(forKey: Self.fullscreenBackgroundKey) ?? "") ?? .living
        lyricsBackground = ArtworkBackgroundMode(rawValue: preferences.string(forKey: Self.lyricsBackgroundKey) ?? "") ?? .living
        livingArtworkStyle = LivingArtworkStyle(rawValue: preferences.string(forKey: Self.livingArtworkStyleKey) ?? "") ?? .mesh
        language = AppLanguage(rawValue: preferences.string(forKey: Self.languageKey) ?? "") ?? .en
        theme = AppTheme(rawValue: preferences.string(forKey: Self.themeKey) ?? "") ?? .system
        primary = ThemeColor(preferences.string(forKey: Self.primaryKey) ?? "") ?? ThemeColor(Self.presets[0])!
    }

    func setPrimary(_ hex: String) {
        guard let color = ThemeColor(hex) else { return }
        primary = color
        preferences.set(color.hex, forKey: Self.primaryKey)
    }
}
