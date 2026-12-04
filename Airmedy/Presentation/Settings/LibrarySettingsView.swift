import SwiftUI
import UniformTypeIdentifiers

struct LibrarySettingsView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var model: LibrarySettingsModel
    @State private var analysisModel: AnalysisSettingsModel?
    @State private var selectingFolder = false
    @State private var folderToRemove: WatchedFolder?
    @State private var selectionError: String?

    init(service: LibraryService, analysis: AnalysisService? = nil) {
        _model = State(initialValue: LibrarySettingsModel(service: service))
        _analysisModel = State(initialValue: analysis.map(AnalysisSettingsModel.init))
    }

    var body: some View {
        Group {
            if model.isLoaded && (analysisModel?.isLoaded ?? true) {
                settingsContent
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("library.loading")
            }
        }
        .task { await model.observe() }
        .task { await analysisModel?.observe() }
        .sheet(isPresented: Binding(
            get: { model.snapshot.busy && !model.snapshot.background && model.snapshot.phase != .idle },
            set: { _ in }
        )) { progress }
        .alert("library.error.title", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) {
            Button("common.close") { model.error = nil }
        } message: { Text(model.error.map { LibrarySettingsModel.message($0, locale: locale) } ?? "") }

        .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                model.add(url)
            case .failure(let error):
                selectionError = error.localizedDescription
            }
        }
        .alert("settings.folders.remove_folder_title", isPresented: Binding(
            get: { folderToRemove != nil },
            set: { if !$0 { folderToRemove = nil } }
        ), presenting: folderToRemove) { folder in
            Button("settings.folders.remove_folder", role: .destructive) {
                model.remove(folder)
                folderToRemove = nil
            }
            .accessibilityIdentifier("library.confirmRemoveFolder")
            Button("common.cancel", role: .cancel) { folderToRemove = nil }
        } message: { _ in
            Text("settings.folders.remove_folder_confirm")
        }
        .alert("settings.folders.added_error", isPresented: Binding(
            get: { selectionError != nil },
            set: { if !$0 { selectionError = nil } }
        )) {
            Button("common.close") { selectionError = nil }
        } message: {
            Text(selectionError ?? "")
        }
        .alert("analysis.error", isPresented: Binding(
            get: { analysisModel?.error != nil }, set: { if !$0 { analysisModel?.error = nil } }
        )) {
            Button("common.close") { analysisModel?.error = nil }
        } message: { Text(analysisModel?.error ?? "") }
    }

    private var settingsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                VStack(alignment: .leading, spacing: 12) {
                    LibraryFoldersSection(model: model, selectingFolder: $selectingFolder, folderToRemove: $folderToRemove)

                    if (!(model.snapshot.busy && model.snapshot.background)
                        && !([.idle, .complete, .indexing] as [LibrarySnapshot.Phase]).contains(model.snapshot.phase))
                        || model.snapshot.failed > 0 {
                        status
                    }
                }

                if let analysisModel { LibraryAnalysisSection(analysis: analysisModel) }

                SettingsSection("settings.sync.interval_title", symbol: "arrow.triangle.2.circlepath") {
                    SettingsCard {
                        HStack(spacing: 20) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("settings.sync.interval_row_title").fontWeight(.semibold)
                                Text("settings.sync.interval_desc")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.muted)
                            }
                            Spacer(minLength: 0)
                            LiquidGlassSelect("settings.sync.interval_row_title", selection: model.binding(\.interval),
                                           options: ["15m", "30m", "1h", "launch", "manual"], identifier: "library.interval") { option, locale in
                                let key: String.LocalizationValue
                                switch option {
                                case "15m": key = "settings.sync.interval_15m"
                                case "30m": key = "settings.sync.interval_30m"
                                case "1h": key = "settings.sync.interval_1h"
                                case "launch": key = "settings.sync.interval_launch"
                                case "manual": key = "settings.sync.interval_manual"
                                default: return option
                                }
                                return String(localized: LocalizedStringResource(key, locale: locale))
                            }
                            .frame(width: 160, alignment: .trailing)
                            .disabled(model.locked)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }

                SettingsSection("settings.library.delimiters_title", symbol: "tag") {
                    SettingsCard {
                        Text("settings.library.delimiters_description")
                            .foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.snapshot.pendingResync {
                            delimiterResyncNotice
                        }
                        DelimiterInput(title: "settings.delimiters.artists", identifier: "artists",
                                       values: model.binding(\.artists), canEdit: !model.locked)
                        DelimiterInput(title: "settings.delimiters.album_artists", identifier: "albumArtists",
                                       values: model.binding(\.albumArtists), canEdit: !model.locked)
                        DelimiterInput(title: "settings.delimiters.genres", identifier: "genres",
                                       values: model.binding(\.genres), canEdit: !model.locked)
                        DelimiterInput(title: "settings.delimiters.composers", identifier: "composers",
                                       values: model.binding(\.composers), canEdit: !model.locked)
                    }
                }
            }
            .font(.system(size: 14))
            // A settings save blocks input briefly without dimming the page.
            .allowsHitTesting(model.locked || !model.busy)
            .settingsPageLayout()
        }
        .accessibilityIdentifier("library.settings")
    }

    private var delimiterResyncNotice: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "info.circle")
                .accessibilityHidden(true)
            Text("settings.delimiters.resync_hint")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("library.pendingResync")
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(palette.warning)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(palette.warning.opacity(0.20))
        }
    }

    private var phaseTitle: LocalizedStringKey {
        switch model.snapshot.phase {
        case .idle: "library.phase.idle"
        case .scanning: "library.phase.scanning"
        case .importing: "library.phase.importing"
        case .splitting: "library.phase.splitting"
        case .removing: "library.phase.removing"
        case .indexing: "settings.sync.optimizing_search"
        case .complete: "library.phase.complete"
        case .cancelled: "library.phase.cancelled"
        case .failed: "library.phase.failed"
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !(model.snapshot.busy && model.snapshot.background)
                && !([.idle, .complete, .indexing] as [LibrarySnapshot.Phase]).contains(model.snapshot.phase) {
                // Optimize Search progress is shown only in its dialog.
                Text(phaseTitle)
            }
            if model.snapshot.failed > 0 {
                Text("library.failed_count \(model.snapshot.failed)")
                    .foregroundStyle(.red)
                ForEach(Array(model.snapshot.issues.enumerated()), id: \.offset) { _, issue in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(issue.path).lineLimit(1).truncationMode(.middle)
                        Text(issue.reason.map { LibrarySettingsModel.message($0, locale: locale) } ?? issue.message).foregroundStyle(palette.muted)
                    }
                    .font(.caption)
                }
            }
        }
        .font(.callout)
    }

    private var progress: some View {
        AppModal(title: phaseTitle) {
            if model.snapshot.total > 0 {
                ProgressView(value: Double(model.snapshot.current), total: Double(model.snapshot.total))
                Text("\(model.snapshot.current) / \(model.snapshot.total)").monospacedDigit()
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
            if !model.snapshot.path.isEmpty {
                progressPath(model.snapshot.path)
            }
        } actions: {
            if model.snapshot.phase != .removing {
                AppButton(title: "common.cancel", role: .cancel) { model.cancel() }
            }
        }
        .interactiveDismissDisabled()
        .accessibilityIdentifier("library.progress")
    }

    private func progressPath(_ path: String) -> some View {
        let components = path as NSString
        return HStack(spacing: 10) {
            Image(systemName: "music.note")
                .foregroundStyle(palette.muted)
                .frame(width: 32, height: 32)
                .background(palette.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: components.lastPathComponent)
                    .font(.callout.weight(.medium))
                Text(verbatim: components.deletingLastPathComponent)
                    .font(.caption)
                    .foregroundStyle(palette.muted)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .help(Text(verbatim: path))
    }
}
