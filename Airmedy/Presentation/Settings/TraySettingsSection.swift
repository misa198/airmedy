import SwiftUI

/// Menu bar controls from desktop General Settings. Style and theme rows appear only
/// while the menu bar item is shown; every change applies immediately.
struct TraySettingsSection: View {
    @Bindable var preferences: TrayPreferences

    var body: some View {
        SettingsSection("settings.behavior.tray_section", symbol: "menubar.rectangle") {
            PlaybackSettingCard {
                PlaybackSettingRow("settings.behavior.show_tray_icon", description: "settings.behavior.show_tray_icon_desc") {
                    Toggle("settings.behavior.show_tray_icon", isOn: $preferences.showIcon)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityIdentifier("tray.showIcon")
                }
                if preferences.showIcon {
                    PlaybackSettingDivider()
                    PlaybackSettingRow("settings.behavior.tray_mode", description: "settings.behavior.tray_mode_desc") {
                        LiquidGlassSelect("settings.behavior.tray_mode", selection: $preferences.mode,
                                       options: TrayMode.allCases, identifier: "tray.mode") { mode, locale in
                            String(localized: LocalizedStringResource(mode.title, locale: locale))
                        }
                            .frame(width: 140)
                    }
                    PlaybackSettingDivider()
                    PlaybackSettingRow("settings.behavior.tray_theme", description: "settings.behavior.tray_theme_desc") {
                        LiquidGlassSelect("settings.behavior.tray_theme", selection: $preferences.theme,
                                       options: AppTheme.allCases, identifier: "tray.theme") { theme, locale in
                            String(localized: LocalizedStringResource(theme.title, locale: locale))
                        }
                            .frame(width: 140)
                    }
                    PlaybackSettingDivider()
                    PlaybackSettingRow("settings.behavior.tray_panel_theme", description: "settings.behavior.tray_panel_theme_desc") {
                        LiquidGlassSelect("settings.behavior.tray_panel_theme", selection: $preferences.panelTheme,
                                       options: AppTheme.allCases, identifier: "tray.panelTheme") { theme, locale in
                            String(localized: LocalizedStringResource(theme.title, locale: locale))
                        }
                            .frame(width: 140)
                    }
                }
            }
        }
    }
}
