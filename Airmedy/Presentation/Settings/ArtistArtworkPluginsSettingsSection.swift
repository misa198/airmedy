import Observation
import SwiftUI
import UniformTypeIdentifiers

struct ArtistArtworkPluginsSettingsSection: View {
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @State private var model: ArtistArtworkPluginsSettingsModel
    @State private var importing = false
    @State private var pluginToRemove: ArtistArtworkPlugin?
    @State private var drag: VerticalReorderDrag?

    init(service: ArtistArtworkPluginService) {
        _model = State(initialValue: ArtistArtworkPluginsSettingsModel(service: service))
    }

    var body: some View {
        VStack(spacing: 24) {
            PlaybackSettingCard {
                PlaybackSettingRow("settings.integrations.artist_artwork.automatic_fetch",
                                   description: "settings.integrations.artist_artwork.automatic_fetch_description") {
                    Toggle("settings.integrations.artist_artwork.automatic_fetch", isOn: Binding(
                        get: { model.automaticFetchEnabled ?? false },
                        set: { model.setAutomaticFetchEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(model.busy || model.automaticFetchEnabled == nil)
                    .accessibilityIdentifier("settings.artistArtworkPlugins.automaticFetch")
                }
            }
            providersCard
        }
        .task { await model.load() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let url): model.install(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    model.error = error.localizedDescription
                }
            }
        }
        .sheet(item: $pluginToRemove) { plugin in
            AppDialog(title: "settings.integrations.lyrics_plugins.remove \(plugin.name)",
                      confirmLabel: "settings.integrations.artist_artwork.remove",
                      onCancel: { pluginToRemove = nil },
                      onConfirm: {
                          pluginToRemove = nil
                          model.remove(plugin.id)
                      }) {
                Text("settings.integrations.lyrics_plugins.remove_confirm \(plugin.name)")
            }
        }
    }

    private var providersCard: some View {
        PlaybackSettingCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("settings.integrations.artist_artwork.providers")
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button("settings.integrations.lyrics_plugins.install") { importing = true }
                        .buttonStyle(SettingsActionStyle())
                        .disabled(model.busy)
                        .accessibilityIdentifier("settings.artistArtworkPlugins.install")
                }
                if model.plugins.isEmpty {
                    if model.loadedPlugins != nil {
                        Text("settings.integrations.artist_artwork.empty")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    } else if model.error == nil {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                } else {
                    Text("settings.integrations.artist_artwork.priority")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                    let ids = model.plugins.map(\.id)
                    VStack(spacing: 0) {
                        ForEach(Array(model.plugins.enumerated()), id: \.element.id) { index, plugin in
                            pluginRow(plugin, index: index, ids: ids)
                        }
                    }
                }
                if let error = model.error {
                    Text("settings.integrations.artist_artwork.error \(error)")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("settings.artistArtworkPlugins.error")
                }
            }
            .padding(20)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.artistArtworkPlugins.providers")
    }

    private func pluginRow(_ plugin: ArtistArtworkPlugin, index: Int, ids: [String]) -> some View {
        let kind = String(localized: plugin.bundled ? "settings.integrations.lyrics_plugins.bundled"
                          : "settings.integrations.lyrics_plugins.installed", locale: locale)
        return PluginReorderRow(id: plugin.id, name: plugin.name, index: index, ids: ids, disabled: model.busy,
                                drag: $drag, move: { model.move($0, to: $1) },
                                accessibilityPrefix: "settings.artistArtworkPlugins") {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: plugin.name).font(.system(size: 14)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(verbatim: [kind, plugin.version].compactMap { $0 }.joined(separator: " · "))
                    if plugin.status != .ready {
                        Text(verbatim: "·")
                        Text(LocalizedStringKey("settings.integrations.lyrics_plugins." + plugin.status.rawValue))
                    }
                    if let url = pluginHomepageURL(plugin.homepage) {
                        Text(verbatim: "·")
                        PluginHomepageLink(url: url)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .lineLimit(1)
                .help(plugin.error ?? "")
            }
        } trailing: {
            if !plugin.bundled {
                Button {
                    pluginToRemove = plugin
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.muted)
                .disabled(model.busy)
                .help(Text("settings.integrations.lyrics_plugins.remove \(plugin.name)"))
                .accessibilityLabel(Text("settings.integrations.lyrics_plugins.remove \(plugin.name)"))
                .accessibilityIdentifier("settings.artistArtworkPlugins.remove.\(plugin.id)")
            }
            Toggle(isOn: Binding(get: { plugin.enabled }, set: { model.setEnabled(plugin.id, $0) })) {
                Text(verbatim: plugin.name)
            }
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(model.busy)
            .accessibilityIdentifier("settings.artistArtworkPlugins.enabled.\(plugin.id)")
        }
    }
}

@MainActor
@Observable
private final class ArtistArtworkPluginsSettingsModel {
    private let service: ArtistArtworkPluginService
    private(set) var loadedPlugins: [ArtistArtworkPlugin]?
    private(set) var automaticFetchEnabled: Bool?
    private(set) var busy = false
    var error: String?

    var plugins: [ArtistArtworkPlugin] { loadedPlugins ?? [] }

    init(service: ArtistArtworkPluginService) { self.service = service }

    func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await reload()
    }

    func install(_ archive: URL) {
        perform { [service] in
            let scoped = archive.startAccessingSecurityScopedResource()
            defer { if scoped { archive.stopAccessingSecurityScopedResource() } }
            try await service.install(archive: archive)
        }
    }

    func remove(_ id: String) {
        perform { [service] in try await service.remove(id: id) }
    }

    func move(_ id: String, to target: Int) {
        perform { [service] in try await service.move(id: id, to: target) }
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        perform { [service] in try await service.setEnabled(id: id, enabled: enabled) }
    }

    func setAutomaticFetchEnabled(_ enabled: Bool) {
        perform { [service] in try await service.setAutomaticFetchEnabled(enabled) }
    }

    private func perform(_ operation: @escaping @Sendable () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await operation()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
            await reload()
        }
    }

    private func reload() async {
        do {
            automaticFetchEnabled = try await service.automaticFetchEnabled()
            loadedPlugins = try await service.list()
        } catch is CancellationError {
        } catch {
            if self.error == nil { self.error = error.localizedDescription }
        }
    }
}
