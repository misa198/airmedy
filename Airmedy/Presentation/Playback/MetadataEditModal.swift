import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MetadataEditModal: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var model: MetadataEditModel
    @State private var tab = "metadata.info"
    @State private var request: Request?
    let track: Track

    private enum Request: Equatable {
        case save, artwork(URL), export(URL), reload
    }

    init(track: Track, library: LibraryService) {
        self.track = track
        _model = State(initialValue: MetadataEditModel(track: track, library: library))
    }

    var body: some View {
        AppModal(title: "context_menu.edit_metadata", width: 720, headerTrailing: {
            AppTabSwitcher(selection: $tab, options: ["metadata.info", "metadata.lyrics"], label: "context_menu.edit_metadata") {
                String(localized: LocalizedStringResource(String.LocalizationValue($0), locale: locale))
            }
        }) {
            Group {
                if tab == "metadata.info" {
                    ScrollView {
                        MetadataInformationForm(model: model, pickArtwork: pickArtwork, exportArtwork: exportArtwork)
                    }
                } else {
                    TextEditor(text: $model.draft.lyrics)
                        .font(.body.monospaced())
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(8)
                        .background(palette.text.opacity(0.06), in: .rect(cornerRadius: 8))
                        .overlay(alignment: .topLeading) {
                            if model.draft.lyrics.isEmpty {
                                Text("metadata.lyrics_placeholder")
                                    .font(.body.monospaced())
                                    .foregroundStyle(palette.muted)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel(Text("metadata.lyrics"))
                        .accessibilityIdentifier("metadata.lyrics")
                }
            }
            .frame(height: 560)
            .disabled(!model.ready || request != nil)
            .overlay {
                if !model.ready && !model.loadFailed {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
        } actions: {
            if model.saving { ProgressView().controlSize(.small) }
            AppButton(title: "common.cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(request != nil)
            if model.loadFailed {
                AppButton(title: "common.refresh", prominent: true) { request = .reload }
                    .disabled(request != nil)
            }
            AppButton(title: "common.save", prominent: true) { request = .save }
                .disabled(!model.ready || request != nil)
                .accessibilityIdentifier("metadata.save")
        }
        .interactiveDismissDisabled(request != nil)
        .alert("common.error", isPresented: Binding(
            get: { model.errorKey != nil },
            set: { if !$0 { model.errorKey = nil; model.errorDetail = nil } }
        )) {
            Button("common.ok", role: .cancel) {
                model.errorKey = nil
                model.errorDetail = nil
            }
        } message: {
            Text(LocalizedStringKey(model.errorKey ?? "common.error"))
            if let detail = model.errorDetail { Text(verbatim: detail) }
        }
        .task { await model.load() }
        .task(id: request) {
            guard let operation = request else { return }
            switch operation {
            case .save:
                if await model.save(), !Task.isCancelled { dismiss() }
            case .artwork(let url): await model.chooseArtwork(url)
            case .export(let url): await model.exportArtwork(to: url)
            case .reload: await model.load()
            }
            request = nil
        }
    }

    private func pickArtwork() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            if response == .OK, let url = panel.url { request = .artwork(url) }
        }
    }

    private func exportArtwork() {
        guard let data = model.originalArtwork else { return }
        let panel = NSSavePanel()
        let png = data.starts(with: [0x89, 0x50, 0x4e, 0x47])
        let webp = data.count >= 12 && data.prefix(4) == Data("RIFF".utf8)
        panel.allowedContentTypes = [png ? .png : (webp ? .webP : .jpeg)]
        panel.nameFieldStringValue = "Artwork." + (png ? "png" : (webp ? "webp" : "jpg"))
        panel.begin { response in
            if response == .OK, let url = panel.url { request = .export(url) }
        }
    }
}

private struct MetadataInformationForm: View {
    @Bindable var model: MetadataEditModel
    let pickArtwork: () -> Void
    let exportArtwork: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 16) {
                MetadataArtwork(image: model.preview, change: pickArtwork,
                                download: model.originalArtwork == nil ? nil : exportArtwork)
                VStack(spacing: 12) {
                    AppTextField(label: "metadata.title", text: $model.draft.title, fieldIdentifier: "metadata.title")
                    AppTextField(label: "track_info.artist", text: $model.draft.artist)
                }
            }
            AppTextField(label: "metadata.album", text: $model.draft.albumTitle)
            AppTextField(label: "metadata.album_artist", text: $model.draft.albumArtist)
            HStack(alignment: .top, spacing: 12) {
                AppTextField(label: "track_info.genre", text: $model.draft.genre)
                AppTextField(label: "track_info.composer", text: $model.draft.composer)
            }
            HStack(alignment: .top, spacing: 12) {
                AppTextField(label: "track_table.releaseDate", text: $model.draft.releaseDate, fieldIdentifier: "metadata.releaseDate")
                AppTextField(label: "track_table.originalDate", text: $model.draft.originalDate, fieldIdentifier: "metadata.originalDate")
            }
            Text("metadata.date_hint").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                number(.trackNumber, label: "track_info.track")
                number(.totalTracks, label: "metadata.total_tracks")
                number(.bpm, label: "track_info.bpm")
            }
            HStack(alignment: .top, spacing: 12) {
                number(.discNumber, label: "track_info.disc")
                number(.totalDiscs, label: "metadata.total_discs")
            }
            HStack(alignment: .top, spacing: 12) {
                AppTextField(label: "track_info.label", text: $model.draft.label)
                AppTextField(label: "track_info.isrc", text: $model.draft.isrc)
            }
        }
        .padding(.horizontal, 2)
    }

    private func number(_ field: MetadataEditModel.NumberField, label: LocalizedStringKey) -> some View {
        AppTextField(label: label, text: Binding(get: { model.numbers[field] ?? "" }, set: { model.numbers[field] = $0 }),
                     clearable: false, fieldIdentifier: "metadata." + field.rawValue)
    }
}

private struct MetadataArtwork: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @FocusState private var focusedAction: Action?
    let image: NSImage?
    let change: () -> Void
    let download: (() -> Void)?

    private enum Action: Hashable { case change, download }

    var body: some View {
        let visible = hovered || focusedAction != nil
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "photo").font(.largeTitle).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .accessibilityHidden(true)
        .frame(width: 112, height: 112)
        .background(palette.text.opacity(0.05))
        .overlay {
            ZStack(alignment: .topTrailing) {
                palette.background.opacity(visible ? 0.2 : 0)
                    .allowsHitTesting(false)
                Button(action: change) {
                    Image(systemName: "pencil")
                        .foregroundStyle(palette.background)
                        .frame(width: 28, height: 28)
                        .background(palette.text, in: Circle())
                        .opacity(visible ? 1 : 0)
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .contentShape(.rect(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .focused($focusedAction, equals: .change)
                .accessibilityLabel(Text("metadata.change_artwork"))
                .accessibilityIdentifier("metadata.changeArtwork")
                .help("metadata.change_artwork")
                if let download {
                    Button(action: download) {
                        Image(systemName: "square.and.arrow.down")
                            .foregroundStyle(palette.background)
                            .frame(width: 28, height: 28)
                            .background(palette.text, in: Circle())
                            .opacity(visible ? 1 : 0)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .focused($focusedAction, equals: .download)
                    .accessibilityLabel(Text("metadata.export_artwork"))
                    .accessibilityIdentifier("metadata.downloadArtwork")
                    .help("metadata.export_artwork")
                    .padding(6)
                }
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: ArtworkCard.hoverDuration), value: visible)
    }
}
