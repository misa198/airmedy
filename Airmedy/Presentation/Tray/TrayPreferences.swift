import AppKit
import Observation
import SwiftUI

/// Menu bar item style, matching desktop `tray_mode`.
enum TrayMode: String, CaseIterable, Identifiable {
    case menu, pill

    var id: Self { self }
    var title: String.LocalizationValue {
        switch self {
        case .menu: "settings.behavior.tray_mode_menu"
        case .pill: "settings.behavior.tray_mode_pill"
        }
    }
}

/// Cosmetic menu bar preferences in isolated native `UserDefaults`. Invalid saved
/// values fall back to the desktop defaults: shown, icon style, system themes.
@Observable
final class TrayPreferences {
    static let showIconKey = "tray.showIcon"
    static let modeKey = "tray.mode"
    static let themeKey = "tray.theme"
    static let panelThemeKey = "tray.panelTheme"
    private let preferences: UserDefaults

    var showIcon: Bool {
        didSet { preferences.set(showIcon, forKey: Self.showIconKey) }
    }
    var mode: TrayMode {
        didSet { preferences.set(mode.rawValue, forKey: Self.modeKey) }
    }
    /// Now Playing pill appearance.
    var theme: AppTheme {
        didSet { preferences.set(theme.rawValue, forKey: Self.themeKey) }
    }
    /// Player panel appearance, independent of the pill and the app windows.
    var panelTheme: AppTheme {
        didSet { preferences.set(panelTheme.rawValue, forKey: Self.panelThemeKey) }
    }

    init(preferences: UserDefaults) {
        self.preferences = preferences
        showIcon = preferences.object(forKey: Self.showIconKey) as? Bool ?? true
        mode = TrayMode(rawValue: preferences.string(forKey: Self.modeKey) ?? "") ?? .menu
        theme = AppTheme(rawValue: preferences.string(forKey: Self.themeKey) ?? "") ?? .system
        panelTheme = AppTheme(rawValue: preferences.string(forKey: Self.panelThemeKey) ?? "") ?? .system
    }
}

extension AppLanguage {
    /// AppKit strings follow the in-app language rather than the macOS language.
    func localized(_ key: String, bundle: Bundle = .main) -> String {
        let localized = bundle.path(forResource: rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? bundle
        return localized.localizedString(forKey: key, value: nil, table: nil)
    }
}

/// Pure tray rules ported from desktop `tray_pill_darwin.go` / `tray.go`.
enum TrayRules {
    struct Metadata: Equatable {
        var title: String
        var artist: String
    }

    /// Panel title/artist. No track: "No track playing" and no artist line.
    static func metadata(_ track: Track?, localize: (String) -> String) -> Metadata {
        guard let track else { return Metadata(title: localize("tray.no_track"), artist: "") }
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = track.rawArtistNames.trimmingCharacters(in: .whitespacesAndNewlines)
        return Metadata(title: title.isEmpty ? localize("tray.unknown_track") : title,
                        artist: artist.isEmpty ? localize("tray.unknown_artist") : artist)
    }

    /// One 60 Hz step of the pill's spectrum bars, styled like a Now Playing
    /// indicator: each band's live level shaped by a symmetric arch whose depth
    /// shrinks as the level grows (`level · arch^(1 − level)`), so moderate passages
    /// show a clear center peak and loud, dense ones flatten toward even bars. Bars
    /// rise faster than they fall. The first two (bass)
    /// bars are eased heavily so they sway; the third bar is the most responsive and
    /// later bars taper slightly. Without fresh levels (nil) bars rest at 2 pt.
    static func barHeights(from heights: [CGFloat], levels: [Float]?, maxHeight: CGFloat) -> [CGFloat] {
        let count = heights.count
        return heights.enumerated().map { index, height in
            let level = levels.flatMap { $0.indices.contains(index) ? CGFloat($0[index]) : nil } ?? 0
            let clamped = min(1, max(0, level))
            let target = max(2, maxHeight * clamped * pow(barArch(index: index, count: count), 1 - clamped))
            let response = barResponse(index: index, count: count)
            let rate = target > height ? 0.25 + 0.45 * response : 0.08 + 0.22 * response
            return height + (target - height) * rate
        }
    }

    /// Height envelope 0.35...1 peaking at the center: 0.35 + 0.65·sin^1.5.
    static func barArch(index: Int, count: Int) -> CGFloat {
        0.35 + 0.65 * pow(sin(.pi * (CGFloat(index) + 0.5) / CGFloat(max(count, 1))), 1.5)
    }

    /// 0 (smoothest) ... 1 (most responsive) by position: rises quadratically to the
    /// peak at 40% (bar 3 of 6), then tapers to 0.75 at the treble end.
    static func barResponse(index: Int, count: Int) -> CGFloat {
        let position = count > 1 ? CGFloat(index) / CGFloat(count - 1) : 0
        let peak: CGFloat = 0.4
        return position <= peak ? pow(position / peak, 2) : 1 - 0.25 * (position - peak) / (1 - peak)
    }

    /// Pill text: "Title • Artist", or the app name without a track.
    static func pillTitle(_ track: Track?, localize: (String) -> String) -> String {
        guard track != nil else { return "Airmedy" }
        let value = metadata(track, localize: localize)
        return value.title + " • " + value.artist
    }

    /// A focus-loss event caused by clicking the menu bar item leaves the panel
    /// open so the click handler can toggle it.
    static func hideAfterFocusLoss(focused: Bool, pointerOverItem: Bool) -> Bool {
        !focused && !pointerOverItem
    }

    /// Bottom-left panel origin below the clicked menu bar item, centered on it and
    /// clamped to the visible frame of the display that received the click. The item
    /// is mirrored onto that display when macOS reports its frame on another screen.
    static func panelOrigin(item: CGRect, itemScreen: CGRect, clickedScreen: CGRect,
                            clickedVisible: CGRect, fallbackMenuBarHeight: CGFloat, size: CGSize) -> CGPoint {
        var centerX = item.midX
        if clickedScreen != itemScreen { centerX = clickedScreen.maxX - (itemScreen.maxX - centerX) }
        var menuBar = clickedScreen.maxY - clickedVisible.maxY
        if menuBar <= 0 { menuBar = fallbackMenuBarHeight }
        let x = max(clickedVisible.minX, min(centerX - size.width / 2, clickedVisible.maxX - size.width))
        return CGPoint(x: x, y: clickedScreen.maxY - menuBar - 4 - size.height)
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
