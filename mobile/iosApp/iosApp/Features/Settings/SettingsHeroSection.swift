import SwiftUI

/// A leading-aligned illustration, title, and description at the top of a
/// settings page, like the feature cards in iOS Settings, with optional action
/// rows underneath. Mirrors Android's `HeroCard`.
struct SettingsHeroSection<Icon: View, Action: View>: View {
    let title: Text
    let description: Text
    @ViewBuilder var icon: Icon
    @ViewBuilder var action: Action

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                icon
                    .accessibilityHidden(true)
                title
                    .font(.title2.weight(.bold))
                description
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)

            action
        }
    }
}

extension SettingsHeroSection where Action == EmptyView {
    init(title: Text, description: Text, @ViewBuilder icon: () -> Icon) {
        self.init(title: title, description: description, icon: icon, action: { EmptyView() })
    }
}

/// The SF Symbol used as a hero illustration.
struct SettingsHeroSymbol: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 32, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(height: 40, alignment: .leading)
    }
}

#Preview {
    NavigationStack {
        List {
            SettingsHeroSection(title: Text("sync_empty_title"), description: Text("sync_empty_description")) {
                SettingsHeroSymbol(systemName: "powerplug")
            }
        }
    }
}
