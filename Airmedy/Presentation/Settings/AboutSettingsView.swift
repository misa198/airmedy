import AppKit
import SwiftUI

struct AboutSettingsView: View {
    let dataDirectory: URL?
    @Environment(\.themePalette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                appIdentity
                resources
            }
            .settingsPageLayout()
        }
    }

    private var appIdentity: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 112, height: 112)
                .padding(.bottom, 8)
                .accessibilityHidden(true)

            Text(verbatim: "Airmedy")
                .font(.system(size: 30, weight: .bold))
                .accessibilityAddTraits(.isHeader)

            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("settings.about.version \(version)")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("settings.about.version")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private var resources: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("settings.about.resources_title")
                .font(.system(size: 14, weight: .bold))
                .accessibilityAddTraits(.isHeader)

            PlaybackSettingCard {
                resourceButton("settings.about.github") {
                    openURL(URL(string: "https://github.com/misa198/airmedy")!)
                }
                PlaybackSettingDivider()
                resourceButton("settings.about.sponsor") {
                    openURL(URL(string: "https://airmedy.pages.dev/sponsor")!)
                }
                PlaybackSettingDivider()
                resourceButton("settings.about.license") {
                    openURL(URL(string: "https://github.com/misa198/airmedy/blob/master/LICENSE")!)
                }
                PlaybackSettingDivider()
                resourceButton("settings.about.third_party_licenses") {
                    openURL(URL(string: "https://github.com/misa198/airmedy/blob/master/NOTICES")!)
                }
                PlaybackSettingDivider()
                resourceButton("settings.about.open_data_folder") {
                    if let dataDirectory { NSWorkspace.shared.open(dataDirectory) }
                }
                .disabled(dataDirectory == nil)
            }
        }
    }

    private func resourceButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    AboutSettingsView(dataDirectory: .applicationSupportDirectory)
        .frame(width: 794, height: 730)
}
