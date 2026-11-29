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
                    formatRows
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

    private var formatRows: some View {
        let formats = model.formats
        let ids = formats.map(\.rawValue)
        return VStack(spacing: 0) {
            ForEach(Array(formats.enumerated()), id: \.element) { index, format in
                let name = formatName(format)
                PluginReorderRow(id: format.rawValue, name: name, index: index, ids: ids,
                                 disabled: model.saving, drag: $formatDrag,
                                 move: { _, target in model.moveFormat(format, to: target) }) {
                    Text(verbatim: name).font(.system(size: 14))
                } trailing: {
                    EmptyView()
                }
            }
        }
    }

    private func formatName(_ format: LyricsFormat) -> String {
        var resource = format.displayName
        resource.locale = locale
        return "\(String(localized: resource)) (.\(format.sidecarExtension))"
    }

    private func providerRow(_ provider: LyricsProviderPreference, index: Int, ids: [String]) -> some View {
        let name = model.name(provider.id)
        let plugin = model.plugin(provider.id)
        return PluginReorderRow(id: provider.id, name: name, index: index, ids: ids,
                                disabled: model.saving, drag: $providerDrag, move: { model.moveProvider($0, to: $1) }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name).font(.system(size: 14)).lineLimit(1)
                if let plugin {
                    let kind = String(localized: plugin.bundled ? "settings.integrations.lyrics_plugins.bundled"
                                      : "settings.integrations.lyrics_plugins.installed", locale: locale)
                    HStack(spacing: 4) {
                        Text(verbatim: [kind, plugin.version].compactMap { $0 }.joined(separator: " · "))
                        if plugin.status != .ready {
                            Text(verbatim: "·")
                            Text(LocalizedStringKey(Self.key + plugin.status.rawValue))
                        }
                        if let url = pluginHomepageURL(plugin.homepage) {
                            Text(verbatim: "·")
                            PluginHomepageLink(url: url)
                        }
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

func pluginHomepageURL(_ value: String?) -> URL? {
    guard let value, let components = URLComponents(string: value),
          let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
          let url = components.url else { return nil }
    return url
}

struct PluginHomepageLink: View {
    let url: URL
    var body: some View {
        Link(destination: url) { Text("Homepage").underline() }
        .help(Text("settings.plugins.open_homepage"))
        .accessibilityLabel(Text("settings.plugins.open_homepage"))
    }
}
