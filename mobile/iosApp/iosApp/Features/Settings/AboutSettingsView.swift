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
                // Placeholder mark until the app icon is exported as an image asset.
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colors.primary.gradient)
                    .frame(width: 64, height: 64)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                    }
            }

            Section {
                LabeledContent {
                    Text(verbatim: version)
                } label: {
                    Text("about_version")
                }
                Link(destination: Self.githubURL) { Text("about_github") }
                Link(destination: Self.sponsorURL) { Text("about_sponsor") }
                Link(destination: Self.licenseURL) { Text("about_license") }
                Link(destination: Self.noticesURL) { Text("about_third_party_licenses") }
            }
        }
        .settingsPage(.about)
    }
}

#Preview {
    NavigationStack {
        AboutSettingsView()
    }
}
