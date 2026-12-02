import SharedLogic
import SwiftUI

/// The track Find Lyrics searches for.
struct FindLyricsTrack: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let durationSeconds: Double
}

/// Find Lyrics (Android `FindLyricsContent` and `FindLyricsPreviewContent`): search the enabled
/// providers with editable terms, preview a candidate as source or rendered lines, and select it
/// as the track's provider lyric.
struct FindLyricsView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var results: [LyricsSearchResult] = []
    @State private var searching = false
    @State private var hasSearched = false
    @State private var searchFailed = false
    @State private var path: [Int] = []
    @FocusState private var titleFocused: Bool

    let track: FindLyricsTrack
    let lyrics: PlayerLyricsModel

    init(track: FindLyricsTrack, lyrics: PlayerLyricsModel) {
        self.track = track
        self.lyrics = lyrics
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
    }

    var body: some View {
        NavigationStack(path: $path) {
            ThemedList {
                Section {
                    field("find_lyrics_track_title", symbol: "music.note", text: $title)
                        .focused($titleFocused)
                        .submitLabel(.search)
                        .onSubmit(search)
                    field("find_lyrics_artist", symbol: "person", text: $artist)
                        .submitLabel(.search)
                        .onSubmit(search)
                    if let duration = Self.duration(track.durationSeconds) {
                        LabeledContent {
                            Text(verbatim: duration).monospacedDigit()
                        } label: {
                            HStack(spacing: 12) {
                                fieldIcon("clock")
                                Text("find_lyrics_duration")
                            }
                        }
                    }
                }
                .disabled(searching)
                Section {
                    Button(action: search) {
                        HStack {
                            if searching { ProgressView().padding(.trailing, 6) }
                            Text(searching ? "find_lyrics_searching" : "find_lyrics_search").fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(colors.primary)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searching)
                    .accessibilityIdentifier("findLyrics.search")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                if hasSearched, results.isEmpty, !searching {
                    Section {
                        Text(searchFailed ? "find_lyrics_search_failed" : "find_lyrics_no_results")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                } else if !results.isEmpty {
                    Section {
                        ForEach(results) { result in
                            NavigationLink(value: result.id) { row(result) }
                        }
                    }
                    .accessibilityIdentifier("findLyrics.results")
                }
            }
            .navigationTitle(Text("track_context_find_lyrics_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: { Text("close") }
                }
            }
            .navigationDestination(for: Int.self) { id in
                if let result = results.first(where: { $0.id == id }) {
                    FindLyricsPreview(track: track, result: result, lyrics: lyrics) { dismiss() }
                }
            }
        }
        .presentationBackground(colors.background)
    }

    private func field(_ placeholder: LocalizedStringResource, symbol: String, text: Binding<String>) -> some View {
        HStack(spacing: 12) {
            fieldIcon(symbol)
            TextField(text: text) { Text(placeholder) }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func fieldIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .foregroundStyle(.secondary)
            .frame(width: 22)
            .accessibilityHidden(true)
    }

    private func row(_ result: LyricsSearchResult) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: result.trackName).font(.body.weight(.semibold)).lineLimit(1)
                Text(verbatim: result.artistName).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: result.provider)
                if let format = result.lyric.format {
                    if format == LyricsFormat.plainText {
                        Text("lyrics_format_plain_text")
                    } else {
                        Text(verbatim: format.name)
                    }
                }
                if let duration = Self.duration(Double(result.durationSeconds)) {
                    Text(verbatim: duration).monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func search() {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !searching else { return }
        hasSearched = true
        searching = true
        searchFailed = false
        results = []
        Task {
            do {
                results = try await lyrics.search(trackID: track.id, title: title, artist: artist)
            } catch {
                searchFailed = !(error is CancellationError)
            }
            searching = false
        }
    }

    static func duration(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// One candidate as its source text or as rendered lines, with Select.
private struct FindLyricsPreview: View {
    private struct Preview {
        let sourceLines: [String]
        let rendered: PreparedLyrics?
    }

    @Environment(\.airmedyColors) private var colors
    @State private var showsSource = true
    @State private var preview: Preview?
    @State private var saving = false
    @State private var saveFailed = false

    let track: FindLyricsTrack
    let result: LyricsSearchResult
    let lyrics: PlayerLyricsModel
    let onSelected: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Picker(selection: $showsSource) {
                Text("find_lyrics_mode_raw").tag(true)
                Text("find_lyrics_mode_preview").tag(false)
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)

            Group {
                if let preview {
                    if showsSource { source(preview.sourceLines) } else { rendered(preview.rendered) }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 8) {
                LyricsCreditText(credit: LyricsCreditText.parse(result.lyric.credit), size: 13)
                    .foregroundStyle(.secondary)
                if saveFailed {
                    Text("find_lyrics_save_failed").font(.footnote).foregroundStyle(.secondary)
                }
                Button(action: select) {
                    Text("find_lyrics_select").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(AirmedyColors.primaryColor)
                .disabled(preview?.rendered == nil || saving)
                .accessibilityIdentifier("findLyrics.select")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(colors.background)
        .navigationTitle(Text("find_lyrics_preview"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let lyric = result.lyric
            preview = await Task.detached(priority: .userInitiated) {
                // "\r\n" is one Character, so CRLF sources split like Kotlin `lines()`.
                Preview(sourceLines: IosLyricsPlugins.shared.sourceText(lyric: lyric).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init),
                        rendered: try? PreparedLyrics.prepare(lyric))
            }.value
        }
    }

    private func select() {
        saving = true
        saveFailed = false
        Task {
            do {
                try await lyrics.select(result, trackID: track.id)
                onSelected()
            } catch {
                saveFailed = true
            }
            saving = false
        }
    }

    /// Numbered, unwrapped source lines that scroll in both directions.
    private func source(_ lines: [String]) -> some View {
        let digits = String(lines.count).count
        return ScrollView([.vertical, .horizontal]) {
            // A lazy stack centers rows wider than its proposal, which hides the line numbers.
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: String(repeating: " ", count: digits - String(index + 1).count) + String(index + 1))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(verbatim: lines[index])
                            .fixedSize()
                            .textSelection(.enabled)
                    }
                }
            }
            .font(.system(.footnote, design: .monospaced))
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityIdentifier("findLyrics.source")
    }

    private func rendered(_ content: PreparedLyrics?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                switch content {
                case .plain(let text):
                    Text(verbatim: text)
                case .timed(let timeline):
                    // One identity per line across groups; nested index IDs would collide.
                    let lines = timeline.groups.flatMap(\.lines)
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: line.text)
                            if !line.displayRomanization.trimmingCharacters(in: .whitespaces).isEmpty {
                                Text(verbatim: line.displayRomanization).font(.footnote).foregroundStyle(.secondary)
                            }
                            if !line.displayTranslation.trimmingCharacters(in: .whitespaces).isEmpty {
                                Text(verbatim: line.displayTranslation).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                case nil:
                    Text("player_lyrics_invalid").foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .accessibilityIdentifier("findLyrics.preview")
    }
}
