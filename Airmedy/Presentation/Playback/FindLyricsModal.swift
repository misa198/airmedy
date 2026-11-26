import SwiftUI

struct FindLyricsModal: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @AppStorage("lyrics.find.renderPreview") private var prefersPreview = false
    @State private var title: String
    @State private var artist: String
    @State private var results: [LyricsSearchResult] = []
    @State private var selection: Int?
    @State private var request: Request?
    @State private var saveFile = false
    @State private var didSearch = false
    @State private var error: LocalizedStringKey?

    let track: Track
    let service: LyricsService
    let player: PlaybackModel

    private enum Request: Equatable {
        case search(String, String)
        case select(LyricsSearchResult, export: Bool)
    }

    init(track: Track, service: LyricsService, player: PlaybackModel) {
        self.track = track
        self.service = service
        self.player = player
        let query = LyricsTrackQuery(track: track)
        _title = State(initialValue: query.title)
        _artist = State(initialValue: query.artist)
    }

    private var selected: LyricsSearchResult? {
        guard let selection, results.indices.contains(selection) else { return nil }
        return results[selection]
    }

    var body: some View {
        AppModal(title: "context_menu.find_lyrics", width: 896, dividesSections: true) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        searchForm
                        Rectangle().fill(palette.separator).frame(height: 1)
                        resultList
                    }
                    .frame(width: (proxy.size.width - 1) / 2)
                    Rectangle().fill(palette.separator).frame(width: 1)
                    preview
                }
            }
            .frame(height: 600)
        } actions: {
            HStack(spacing: 8) {
                Toggle("lyrics.save_to_file", isOn: $saveFile)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(palette.accent)
                    .accessibilityIdentifier("lyrics.find.saveFile")

                Text("lyrics.save_to_file")
                    .accessibilityHidden(true)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if request == nil { saveFile.toggle() }
                    }
            }
            .fixedSize(horizontal: true, vertical: false)
            .disabled(request != nil)

            Spacer()

            AppButton(title: "common.cancel", role: .cancel) { dismiss() }
                .accessibilityIdentifier("lyrics.find.cancel")
                .keyboardShortcut(.cancelAction)
            AppButton(title: "lyrics.select", prominent: true) {
                if let selected { request = .select(selected, export: saveFile) }
            }
            .accessibilityIdentifier("lyrics.find.select")
            .disabled(selected == nil || request != nil)
        }
        .task(id: request) {
            if let request { await perform(request) }
        }
    }

    private var searchForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppTextField(label: "lyrics.track_title", text: $title, symbol: "music.note", fieldIdentifier: "lyrics.find.title")
            HStack(alignment: .top, spacing: 8) {
                AppTextField(label: "lyrics.track_artist", text: $artist, symbol: "person", fieldIdentifier: "lyrics.find.artist")
                AppTextField(label: "track_info.duration", text: .constant(lyricsDuration(track.duration)),
                             symbol: "clock", clearable: false)
                    .monospacedDigit()
                    .disabled(true)
                    .frame(width: 104)
            }
            AppButton(title: "lyrics.search", prominent: true, fullWidth: true, action: search)
                .accessibilityIdentifier("lyrics.find.search")
                .disabled(!canSearch)
                .padding(.top, 8)
        }
        .padding(16)
        .disabled(request != nil)
        .onSubmit(search)
    }

    private var resultList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error {
                Text(error).foregroundStyle(palette.muted).padding(16)
            }
            if request != nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: results.isEmpty ? .infinity : nil)
                    .padding(8)
            }
            if !results.isEmpty {
                List(selection: $selection) {
                    ForEach(results.indices, id: \.self) { index in
                        let isSelected = selection == index
                        LyricsResultRow(result: results[index], fallbackTitle: title)
                            .foregroundStyle(isSelected ? palette.accentForeground : palette.text)
                            .listRowInsets(.horizontal, 10)
                            .listRowBackground(isSelected ? palette.accent : nil)
                            .tag(index)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .disabled(request != nil)
                .accessibilityIdentifier("lyrics.find.results")
            } else if didSearch, request == nil, error == nil {
                Text("lyrics.no_results")
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var preview: some View {
        let canPreview = selected.map { $0.format != .plainText } ?? false
        let rendersPreview = canPreview && prefersPreview
        return VStack(spacing: 0) {
            HStack {
                Text("lyrics.find.content")
                    .fontWeight(.semibold)
                Spacer()
                Toggle("lyrics.find.preview_mode", isOn: canPreview ? $prefersPreview : .constant(false))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(palette.accent)
                    .disabled(!canPreview)
                    .accessibilityIdentifier("lyrics.find.previewMode")
            }
            .font(.body)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Rectangle().fill(palette.separator).frame(height: 1)

            if let selected {
                LyricsSearchPreview(result: selected, rendered: rendersPreview, service: service)
                    .id(rendersPreview)
                    .id(selection)
            } else {
                Text("lyrics.select_to_preview")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lyrics.find.previewPlaceholder")
                    .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var canSearch: Bool {
        request == nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func search() {
        guard canSearch else { return }
        selection = nil
        results = []
        request = .search(title.trimmingCharacters(in: .whitespacesAndNewlines), artist)
    }

    private func perform(_ operation: Request) async {
        error = nil
        do {
            switch operation {
            case let .search(title, artist):
                let found = try await service.search(title: title, artist: artist, track: track)
                try Task.checkCancellation()
                results = found
                didSearch = true
            case .select(let result, let export):
                try await player.selectLyrics(result, trackID: track.id)
                if export {
                    do {
                        try await player.exportLyrics(result, track: track)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.error = "lyrics.export_failed"
                        break
                    }
                }
                try Task.checkCancellation()
                dismiss()
            }
        } catch {
            guard !Task.isCancelled else { return }
            switch operation {
            case .search: self.error = "lyrics.load_failed"
            case .select: self.error = "lyrics.save_failed"
            }
        }
        request = nil
    }
}

private struct LyricsResultRow: View {
    let result: LyricsSearchResult
    let fallbackTitle: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: result.trackName.isEmpty ? fallbackTitle : result.trackName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(verbatim: result.artistName)
                    .font(.caption)
                    .opacity(0.8)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 4) {
                    Text(verbatim: result.providerName ?? result.provider)
                    Text(verbatim: "·")
                    switch result.format {
                    case .lrc: Text(verbatim: "LRC")
                    case .ttml: Text(verbatim: "TTML")
                    case .plainText: Text(result.format.displayName)
                    }
                }
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.4)) }
                Text(verbatim: lyricsDuration(result.duration))
                    .font(.caption2.monospacedDigit())
                    .opacity(0.8)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private func lyricsDuration(_ seconds: Int) -> String {
    String(format: "%d:%02d", seconds / 60, seconds % 60)
}
