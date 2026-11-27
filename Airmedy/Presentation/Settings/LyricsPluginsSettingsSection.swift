import SwiftUI
import UniformTypeIdentifiers

/// Lyrics providers (enable, reorder, install ZIP, uninstall) and global format priority.
struct LyricsPluginsSettingsSection: View {
    private static let key = "settings.integrations.lyrics_plugins."

    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var model: LyricsPluginsSettingsModel
    @State private var importing = false
    @State private var pluginToRemove: LyricsPlugin?
    @State private var providerDrag: VerticalReorderDrag?
    @State private var formatDrag: VerticalReorderDrag?

    init(service: LyricsPluginService) {
        _model = State(initialValue: LyricsPluginsSettingsModel(service: service))
    }

    var body: some View {
        let providerIDs = model.providers.map(\.id)
        let formatIDs = model.formats.map(\.rawValue)
        VStack(spacing: 24) {
            SettingsCard {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Text("settings.integrations.lyrics_plugins.providers")
                            .font(.system(size: 14, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        Button("settings.integrations.lyrics_plugins.install") { importing = true }
                            .buttonStyle(SettingsActionStyle())
                            .disabled(model.saving)
                            .accessibilityIdentifier("settings.lyricsPlugins.install")
                    }
                    Text("settings.integrations.lyrics_plugins.priority_hint")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                    VStack(spacing: 0) {
                        ForEach(Array(model.providers.enumerated()), id: \.element.id) { index, provider in
                            providerRow(provider, index: index, ids: providerIDs)
                        }
                    }
                    if let error = model.error {
                        Text("settings.integrations.lyrics_plugins.error \(error)")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings.lyricsPlugins.error")
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.lyricsPlugins.providers")

            SettingsCard {
                VStack(alignment: .leading, spacing: 16) {
                    Text("settings.integrations.lyrics_plugins.formats")
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("settings.integrations.lyrics_plugins.formats_hint")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                    VStack(spacing: 0) {
                        ForEach(Array(model.formats.enumerated()), id: \.element) { index, format in
                            let name = formatName(format)
                            LyricsReorderRow(id: format.rawValue, name: name,
                                             index: index, ids: formatIDs, disabled: model.saving, drag: $formatDrag,
                                             move: { id, target in
                                                 if let format = LyricsFormat(rawValue: id) { model.moveFormat(format, to: target) }
                                             }) {
                                Text(verbatim: name).font(.system(size: 14))
                            } trailing: {
                                EmptyView()
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.lyricsPlugins.formats")
        }
        .task { await model.load() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            if case .success(let url) = result { model.install(url) }
        }
        .alert("settings.integrations.lyrics_plugins.remove \(pluginToRemove.map { model.name($0.id) } ?? "")",
               isPresented: Binding(get: { pluginToRemove != nil },
                                    set: { if !$0 { pluginToRemove = nil } }),
               presenting: pluginToRemove) { plugin in
            Button("settings.integrations.lyrics_plugins.remove \(model.name(plugin.id))", role: .destructive) {
                pluginToRemove = nil
                model.remove(plugin.id)
            }
            .disabled(model.saving)
            .accessibilityIdentifier("settings.lyricsPlugins.confirmRemove")
            Button("common.cancel", role: .cancel) { pluginToRemove = nil }
                .accessibilityIdentifier("settings.lyricsPlugins.cancelRemove")
        } message: { plugin in
            Text("settings.integrations.lyrics_plugins.remove_confirm \(model.name(plugin.id))")
        }
    }

    private func formatName(_ format: LyricsFormat) -> String {
        var resource = format.displayName
        resource.locale = locale
        return String(localized: resource)
    }

    private func providerRow(_ provider: LyricsProviderPreference, index: Int, ids: [String]) -> some View {
        let name = model.name(provider.id)
        let plugin = model.plugin(provider.id)
        return LyricsReorderRow(id: provider.id, name: name, index: index, ids: ids,
                                disabled: model.saving, drag: $providerDrag, move: { model.moveProvider($0, to: $1) }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name).font(.system(size: 14)).lineLimit(1)
                if let plugin {
                    HStack(spacing: 4) {
                        Text(LocalizedStringKey(Self.key + (plugin.bundled ? "bundled" : "installed")))
                        Text(verbatim: "·")
                        Text(LocalizedStringKey(Self.key + plugin.status.rawValue))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .help(plugin.error)
                }
            }
        } trailing: {
            if let plugin, !plugin.bundled {
                Button {
                    pluginToRemove = plugin
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.muted)
                .disabled(model.saving)
                .help(Text("settings.integrations.lyrics_plugins.remove \(name)"))
                .accessibilityLabel(Text("settings.integrations.lyrics_plugins.remove \(name)"))
                .accessibilityIdentifier("settings.lyricsPlugins.remove.\(provider.id)")
            }
            Toggle(isOn: Binding(get: { provider.enabled }, set: { model.setEnabled(provider.id, $0) })) {
                Text(verbatim: name)
            }
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(model.saving)
            .accessibilityIdentifier("settings.lyricsPlugins.enabled.\(provider.id)")
        }
    }
}

private struct LyricsReorderRow<Content: View, Trailing: View>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var gestureActive = false

    let id: String
    let name: String
    let index: Int
    let ids: [String]
    let disabled: Bool
    @Binding var drag: VerticalReorderDrag?
    let move: (String, Int) -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    private let rowHeight: CGFloat = 56
    private var reorderAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }
    private var activeDrag: VerticalReorderDrag? { drag?.ids == ids ? drag : nil }

    var body: some View {
        let lifted = activeDrag?.source == index
        let neighborOffset = activeDrag?.neighborOffset(at: index) ?? 0
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                handle
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: rowHeight)
            .contentShape(Rectangle())
            .highPriorityGesture(reorderGesture, isEnabled: !disabled && ids.count > 1)
            trailing
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(lifted ? palette.separator : .clear, in: RoundedRectangle(cornerRadius: 10))
        .background(lifted ? palette.surface : .clear, in: RoundedRectangle(cornerRadius: 10))
        .offset(y: neighborOffset)
        .animation(reorderAnimation, value: neighborOffset)
        .offset(y: lifted ? activeDrag?.offset ?? 0 : 0)
        .zIndex(lifted ? 1 : 0)
        .onChange(of: gestureActive) { _, active in
            if !active, drag.map({ $0.ids[$0.source] }) == id {
                withAnimation(reorderAnimation) { drag = nil }
            }
        }
        .opacity(disabled ? 0.6 : 1)
    }

    private var handle: some View {
        Image(.gripVertical)
            .resizable()
            .frame(width: 16, height: 16)
            .foregroundStyle(palette.muted.opacity(0.7))
            .frame(width: 24, height: 28, alignment: .leading)
            .contentShape(Rectangle())
            .focusable(!disabled)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { reorder(by: -1) }
            .onKeyPress(.downArrow) { reorder(by: 1) }
            .help(Text("settings.integrations.lyrics_plugins.reorder \(name)"))
            .accessibilityElement()
            .accessibilityLabel(Text("settings.integrations.lyrics_plugins.reorder \(name)"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: _ = reorder(by: 1)
                case .decrement: _ = reorder(by: -1)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("settings.lyricsPlugins.reorder.\(id)")
    }

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                let translation = value.translation.height
                if var current = activeDrag, current.source == index {
                    current.translation = translation
                    drag = current
                } else if drag == nil, abs(translation) >= 4 {
                    drag = VerticalReorderDrag(ids: ids, source: index, stride: rowHeight, translation: translation)
                }
            }
            .onEnded { value in
                guard var current = activeDrag, current.source == index else { return }
                current.translation = value.translation.height
                withAnimation(reorderAnimation) {
                    drag = nil
                    if !disabled, current.destination != index { move(id, current.destination) }
                }
            }
    }

    private func reorder(by offset: Int) -> KeyPress.Result {
        let target = index + offset
        guard !disabled, drag == nil, ids.indices.contains(target) else { return .ignored }
        withAnimation(reorderAnimation) { move(id, target) }
        return .handled
    }
}
