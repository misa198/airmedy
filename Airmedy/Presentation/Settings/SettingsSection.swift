import SwiftUI

extension View {
    func settingsPageLayout() -> some View {
        frame(maxWidth: 768, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity)
    }
}

struct SettingsSection<Actions: View, Content: View>: View {
    @Environment(\.themePalette) private var palette
    var title: LocalizedStringKey? = nil
    var symbol: String? = nil
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if title != nil || Actions.self != EmptyView.self {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        heading
                        Spacer(minLength: 0)
                        actions
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        heading
                        actions
                    }
                }
            }
            content
        }
    }

    @ViewBuilder private var heading: some View {
        if let title {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                Text(title)
                    .textCase(.uppercase)
                    .tracking(1)
                    .accessibilityAddTraits(.isHeader)
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(palette.muted)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

extension SettingsSection where Actions == EmptyView {
    init(_ title: LocalizedStringKey? = nil, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.actions = EmptyView()
        self.content = content()
    }
}

struct SettingsCard<Content: View>: View {
    @Environment(\.themePalette) private var palette
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            content
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(palette.text.opacity(0.04))
        }
    }
}

struct SettingsActionStyle: ButtonStyle {
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var primary = false
    var weight: Font.Weight = .semibold

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: weight))
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .foregroundStyle(primary ? palette.accentForeground : palette.text)
            .background(primary ? Color.accentColor : palette.text.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 12))
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
    }
}
