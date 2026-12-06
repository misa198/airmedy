import SwiftUI

struct AboutSettingsView: View {
    @Environment(\.airmedyColors) private var colors
    private static let githubURL = URL(string: "https://github.com/misa198/airmedy")!
    private static let sponsorURL = URL(string: "https://airmedy.pages.dev/sponsor")!
    private static let licenseURL = URL(string: "https://github.com/misa198/airmedy/blob/master/LICENSE")!
    private static let noticesURL = URL(string: "https://github.com/misa198/airmedy/blob/master/NOTICES")!

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        ThemedList {
            SettingsHeroSection(
                title: Text(verbatim: "Airmedy"),
                description: Text("about_description")
            ) {
                SettingsIcon(size: 64, tint: colors.primary) {
                    Image(.aboutAppIcon)
                        .resizable()
                        .scaledToFit()
                }
            }

            Section {
                LabeledContent {
                    Text(verbatim: version)
                } label: {
                    Text("about_version")
                }
                linkRow("about_github", destination: Self.githubURL)
                linkRow("about_sponsor", destination: Self.sponsorURL)
                linkRow("about_license", destination: Self.licenseURL)
                linkRow("about_third_party_licenses", destination: Self.noticesURL)
            }
        }
        .settingsPage(.about)
    }

    private func linkRow(_ title: LocalizedStringKey, destination: URL) -> some View {
        Link(destination: destination) {
            HStack {
                Text(title)
                    .foregroundStyle(colors.textMain)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(colors.textMuted)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    NavigationStack {
        AboutSettingsView()
    }
}
