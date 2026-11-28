import SwiftUI

struct PlaybackSettingCard<Content: View>: View {
    @Environment(\.themePalette) private var palette
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.text.opacity(0.04)))
    }
}

struct PlaybackSettingDivider: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        palette.text.opacity(0.045).frame(height: 1)
    }
}

struct PlaybackSettingRow<Detail: View, Control: View>: View {
    @Environment(\.themePalette) private var palette
    let title: LocalizedStringKey
    let detail: Detail
    let control: Control

    init(_ title: LocalizedStringKey, @ViewBuilder detail: () -> Detail, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail()
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 16) {
            label.frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 14, weight: .semibold))
            detail.font(.system(size: 12)).foregroundStyle(palette.muted)
        }
    }
}

extension PlaybackSettingRow where Detail == Text {
    init(_ title: LocalizedStringKey, description: LocalizedStringKey, @ViewBuilder control: () -> Control) {
        self.init(title, detail: { Text(description) }, control: control)
    }
}
