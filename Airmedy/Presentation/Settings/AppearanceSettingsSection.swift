import SwiftUI

struct AppearanceSettingsSection: View {
    @Bindable var appearance: AppearanceState
    @Environment(\.themePalette) private var palette

    var body: some View {
        SettingsSection("appearance.title", symbol: "sun.max") {
            VStack(spacing: 0) {
                row("settings.appearance.language", description: "settings.appearance.select_language", symbol: "character.bubble") {
                    LiquidGlassSelect("settings.appearance.language", selection: $appearance.language,
                                   options: AppLanguage.allCases, identifier: "appearance.language") {
                        language, _ in language.title
                    }
                    .frame(width: 140, alignment: .trailing)
            }
            palette.text.opacity(0.045).frame(height: 1)
            row("appearance.theme", description: "settings.appearance.theme_desc", symbol: themeSymbol) {
                LiquidGlassSelect("appearance.theme", selection: $appearance.theme,
                               options: AppTheme.allCases, identifier: "appearance.theme") {
                    theme, locale in String(localized: LocalizedStringResource(theme.title, locale: locale))
                }
                .frame(width: 140, alignment: .trailing)
            }
            palette.text.opacity(0.045).frame(height: 1)
            row("appearance.primary_color", description: "settings.appearance.primary_color_desc", symbol: "paintpalette") {
                AppearanceColorPicker(appearance: appearance)
            }
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.text.opacity(0.04)))
        }
    }

    private var themeSymbol: String {
        switch appearance.theme {
        case .system: "display"
        case .light: "sun.max"
        case .dark: "moon"
        case .black: "circle"
        }
    }

    private func row<Control: View>(_ title: LocalizedStringKey, description: LocalizedStringKey,
                                    symbol: String, @ViewBuilder control: () -> Control) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                rowLabel(title, description: description, symbol: symbol)
                Spacer(minLength: 12)
                control()
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 12) {
                rowLabel(title, description: description, symbol: symbol)
                control().frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
    }

    private func rowLabel(_ title: LocalizedStringKey, description: LocalizedStringKey, symbol: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .frame(width: 36, height: 36)
                .background(palette.text.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(description).font(.system(size: 12)).foregroundStyle(palette.muted)
            }
        }
    }
}
