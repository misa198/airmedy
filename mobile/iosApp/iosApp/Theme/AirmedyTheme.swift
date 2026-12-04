import SwiftUI

/// Applies the selected theme to a view hierarchy: forces the colour scheme,
/// publishes the matching `AirmedyColors`, and tints controls (switches,
/// sliders, pickers, links) with primary.
private struct AirmedyThemeModifier: ViewModifier {
    let mode: ThemeMode
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let colors = mode.colors(for: colorScheme)
        content
            .environment(\.airmedyColors, colors)
            // Only tint here: a root foregroundStyle would override the tab
            // bar's selected icon colour and break the primary selection.
            .tint(colors.primary)
            .preferredColorScheme(mode.preferredColorScheme)
    }
}

extension View {
    func airmedyTheme(_ mode: ThemeMode) -> some View {
        modifier(AirmedyThemeModifier(mode: mode))
    }
}

/// A grouped list drawn with the theme's background and card surfaces.
struct ThemedList<Content: View>: View {
    @Environment(\.airmedyColors) private var colors
    @ViewBuilder var content: Content

    var body: some View {
        List {
            Group {
                content
            }
            .listRowBackground(colors.card)
        }
        .scrollContentBackground(.hidden)
        .background(colors.background)
    }
}
