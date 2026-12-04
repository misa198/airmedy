import SwiftUI

struct LibrarySearchField: View {
    @Environment(\.airmedyColors) private var colors
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    var prompt: LocalizedStringResource = "library_search"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(colors.textMuted)
                .accessibilityHidden(true)
            TextField(text: $query) { Text(prompt) }
                .focused(focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { focused.wrappedValue = false }

            if !query.isEmpty {
                Button("text_field_clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(colors.textMuted)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 0)
        .frame(minHeight: 44)
        .background(colors.navigationActive, in: Capsule())
    }
}

struct LibraryPlaybackActions: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    let trackIDs: [String]

    var body: some View {
        HStack(spacing: 8) {
            Button {
                playback?.play(trackIDs)
            } label: {
                playbackLabel("player_play", symbol: "play.fill")
            }
            Button {
                playback?.shuffle(trackIDs)
            } label: {
                playbackLabel("player_shuffle", symbol: "shuffle")
            }
        }
        .buttonStyle(.plain)
        .disabled(playback == nil)
        .opacity(playback == nil ? 0.45 : 1)
    }

    private func playbackLabel(_ title: LocalizedStringResource, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(colors.primary)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(colors.glass, in: Capsule())
            .overlay { Capsule().strokeBorder(colors.borderGlass) }
            .contentShape(.capsule)
    }
}

struct LibrarySortMenu<Option: Hashable, Extra: View>: View {
    @Environment(\.airmedyColors) private var colors

    @Binding var sort: Option
    @Binding var ascending: Bool
    let options: [Option]
    let optionTitle: (Option) -> LocalizedStringResource
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        Menu {
            Picker(selection: $sort) {
                ForEach(options, id: \.self) { option in
                    Text(optionTitle(option)).tag(option)
                }
            } label: {
                Text("sort_by")
            }
            .pickerStyle(.inline)

            Button(ascending ? "sort_order_asc" : "sort_order_desc",
                   systemImage: ascending ? "arrow.up" : "arrow.down") {
                ascending.toggle()
            }
            extra()
        } label: {
            Label("sort_by", systemImage: "line.3.horizontal.decrease")
        }
        .menuOrder(.fixed)
        .tint(colors.textMain)
    }
}

enum LibraryQueueActions {
    @MainActor
    static func items(playback: PlaybackModel, trackIDs: [String], showAddToQueue: Bool = true,
                      locale: Locale) -> [LibraryMenuItem] {
        var items: [LibraryMenuItem] = [
            .action("track_context_play_next", "text.line.first.and.arrowtriangle.forward", locale: locale) {
                playback.playNext(trackIDs)
            }
        ]
        if showAddToQueue {
            items.append(.action("track_context_add_to_queue", "text.append", locale: locale) {
                playback.append(trackIDs)
            })
        }
        return items
    }
}

struct LibraryBrowseStatus: View {
    let query: String
    let isLoaded: Bool
    let loadFailed: Bool
    let emptyTitle: LocalizedStringResource
    let errorTitle: LocalizedStringResource
    let symbol: String

    var body: some View {
        if loadFailed {
            ContentUnavailableView { Label(errorTitle, systemImage: "exclamationmark.triangle") }
        } else if !isLoaded {
            ProgressView().padding()
        } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView { Label(emptyTitle, systemImage: symbol) }
        } else {
            ContentUnavailableView.search(text: query)
        }
    }
}

struct LibraryArtworkRowLabel: View {
    @Environment(\.airmedyColors) private var colors

    let title: String
    let subtitle: String
    let artworkURL: URL?

    var body: some View {
        HStack(spacing: 12) {
            ArtworkCard(url: artworkURL, maxPixelSize: 160, cornerRadius: 8, placeholderSize: 20)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(colors.textMain)
                Text(subtitle).font(.subheadline).foregroundStyle(colors.textMuted)
            }
            .lineLimit(1)
        }
    }
}
