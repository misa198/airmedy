import SwiftUI

/// Top-level destinations of the app shell, mirroring Android's `AppDestination`.
enum AppTab: String, CaseIterable, Hashable, Identifiable {
    case home
    case insight
    case library
    case settings

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .home: "destination_home"
        case .insight: "destination_insight"
        case .library: "destination_library"
        case .settings: "destination_settings"
        }
    }

    var placeholder: LocalizedStringResource {
        switch self {
        case .home: "placeholder_home"
        case .insight: "placeholder_insight"
        case .library: "placeholder_library"
        case .settings: "placeholder_settings"
        }
    }

    /// SF Symbol name. The tab bar applies the filled variant for the selected tab.
    var symbol: String {
        switch self {
        case .home: "house"
        case .insight: "chart.bar.xaxis"
        case .library: "music.note.square.stack.fill"
        case .settings: "gearshape"
        }
    }
}
