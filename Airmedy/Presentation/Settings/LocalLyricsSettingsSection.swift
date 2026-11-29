import SwiftUI
import UniformTypeIdentifiers

struct LocalLyricsSettingsSection: View {
    @Environment(\.themePalette) private var palette
    let service: LyricsService
    @State private var settings = LocalLyricsSettings()
    @State private var subfolderName = ""
    @State private var loaded = false
    @State private var selectingFolder = false
    @State private var busy = false
    @State private var error: LocalizedStringKey?

    var body: some View {
        PlaybackSettingCard {
            sourceRow("lyrics.prefer_local", description: "settings.integrations.prefer_local_lyrics_desc",
                      setting: \.preferLocal)
            PlaybackSettingDivider()
            sourceRow("lyrics.subfolder_enabled", description: "settings.integrations.lyrics_subfolder_desc",
                      setting: \.subfolderEnabled)
            if settings.subfolderEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    AppTextField(label: "lyrics.subfolder_name", text: $subfolderName, symbol: "folder",
                                 showsLabel: false, fieldIdentifier: "settings.lyrics.subfolderName")
                        .onSubmit(saveSubfolderName)
                    Text("lyrics.save_subfolder_hint")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }
                .padding([.horizontal, .bottom], 20)
            }
            PlaybackSettingDivider()
            sourceRow("lyrics.folder_enabled", description: "settings.integrations.lyrics_folder_desc",
                      setting: \.folderEnabled)
            if settings.folderEnabled {
                dedicatedFolderRow
            }
            if let error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], 20)
            }
            PlaybackSettingDivider()
            supportedExtensions
        }
        .disabled(busy || !loaded)
        .task {
            do {
                let value = try await service.settings()
                try Task.checkCancellation()
                settings = value
                subfolderName = value.subfolderName
                loaded = true
            } catch {
                if !Task.isCancelled { self.error = "lyrics.settings_failed" }
            }
        }
        .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder]) { result in
            save(errorMessage: "lyrics.folder_failed") {
                let folder = try await service.selectFolder(result.get())
                return try await service.updateSettings { $0.folder = folder }
            }
        }
    }

    private var supportedExtensions: some View {
        let extensions = LyricsFormat.allCases.map { "." + $0.sidecarExtension }.joined(separator: ", ")
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "questionmark.circle")
                .accessibilityHidden(true)
            Text("settings.integrations.lyrics_supported_extensions \(extensions)")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.lyrics.supportedExtensions")
        }
        .font(.caption)
        .foregroundStyle(palette.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var dedicatedFolderRow: some View {
        HStack(spacing: 12) {
            if let path = settings.folder?.path {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .foregroundStyle(palette.muted)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: URL(fileURLWithPath: path).lastPathComponent)
                            .font(.system(size: 13, weight: .semibold))
                        Text(verbatim: path)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.muted)
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 32)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.text.opacity(0.04), in: .rect(cornerRadius: 10))
                .help(Text(verbatim: path))
            } else {
                Spacer(minLength: 0)
            }

            Button("lyrics.choose_folder") { selectingFolder = true }
                .buttonStyle(SettingsActionStyle())
                .fixedSize()
        }
        .padding([.horizontal, .bottom], 20)
    }

    private func sourceRow(_ key: String, description: LocalizedStringKey,
                           setting: WritableKeyPath<LocalLyricsSettings, Bool> & Sendable) -> some View {
        let title = LocalizedStringKey(key)
        return PlaybackSettingRow(title, description: description) {
            Toggle(title, isOn: Binding(get: { settings[keyPath: setting] }, set: { enabled in
                save { try await service.updateSettings { $0[keyPath: setting] = enabled } }
            }))
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityIdentifier(key)
        }
    }

    private func saveSubfolderName() {
        let name = subfolderName
        save {
            let value = try await service.updateSettings { $0.subfolderName = name }
            subfolderName = value.subfolderName
            return value
        }
    }

    private func save(errorMessage: LocalizedStringKey = "lyrics.settings_failed",
                      _ operation: @escaping () async throws -> LocalLyricsSettings) {
        guard loaded, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                settings = try await operation()
                error = nil
            } catch LyricsSettingsError.invalidSubfolder {
                error = "lyrics.invalid_subfolder"
            } catch {
                self.error = errorMessage
            }
        }
    }
}
