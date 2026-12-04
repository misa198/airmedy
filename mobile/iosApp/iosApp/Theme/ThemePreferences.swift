import Foundation
import Observation
import SwiftUI

/// The app's colour mode, matching Android's `ThemeMode` and its storage values.
enum ThemeMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark
    case oled

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .system: "theme_system"
        case .light: "theme_light"
        case .dark: "theme_dark"
        case .oled: "theme_oled"
        }
    }

    /// The scheme forced on the window, or `nil` to follow the system.
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark, .oled: .dark
        }
    }

    /// The palette for this mode given the effective system scheme.
    func colors(for systemScheme: ColorScheme) -> AirmedyColors {
        switch self {
        case .system: systemScheme == .dark ? .dark : .light
        case .light: .light
        case .dark: .dark
        case .oled: .oled
        }
    }
}

/// Persists the selected theme. The app owns one instance and shares it
/// through the environment.
@MainActor
@Observable
final class ThemePreferences {
    static let themeModeKey = "theme_mode"

    private let defaults: UserDefaults

    var themeMode: ThemeMode {
        didSet { defaults.set(themeMode.rawValue, forKey: Self.themeModeKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.themeMode = defaults.string(forKey: Self.themeModeKey).flatMap(ThemeMode.init(rawValue:)) ?? .system
    }
}
