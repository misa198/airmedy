import OSLog
import SwiftUI
import UIKit

struct LibraryTracksView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @AppStorage("library.tracks.sort") private var sort = LibraryTrackSort.name
    @AppStorage("library.tracks.ascending") private var ascending = true
    @ScaledMetric(relativeTo: .body) private var searchHeight = 44.0
    @State private var query = ""
    @State private var didSetInitialPosition = false
    @State private var initialPositionReady = false
    @State private var searchInViewport = false
    @State private var scrolledPastPlaybackActions = false
    @State private var searchDrag = LibraryTrackSearchDrag()
    @FocusState private var searchFocused: Bool
    @State private var source: Source?
    @State private var results: LibraryTrackResults?
    @State private var loadFailed = false

    var body: some View {
        let revision = syncModel?.libraryRevision ?? 0
        let request = Request(sourceID: source?.id, query: query, sort: sort, ascending: ascending)

        ScrollViewReader { scroll in
            trackList(scroll: scroll)
                .overlay(alignment: .trailing) {
                    if let sections = results?.sections, sections.first?.label != nil {
                        LibraryTrackIndex(sections: sections) { trackID in
                            searchFocused = false
                            scroll.scrollTo(trackID, anchor: .top)
                        }
                        .ignoresSafeArea(.container, edges: .bottom)
                    }
                }
        }
        .background(colors.background)
        .navigationTitle(Text("library_tracks"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(scrolledPastPlaybackActions ? .automatic : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
        }
        .accessibilityIdentifier("screen.library.tracks")
        .task(id: revision) {
            if source?.revision != revision {
                source = nil
                results = nil
            }
            loadFailed = false
            do {
                let tracks = try await syncModel?.libraryTracks() ?? []
                try Task.checkCancellation()
                source = Source(revision: revision, tracks: tracks)
            } catch {
                guard !Task.isCancelled else { return }
                loadFailed = true
                Log.sync.error("Unable to load tracks: \(String(describing: error))")
            }
        }
        .task(id: request) {
            guard let source else { return }
            do {
                let result = try await LibraryTrackResults.make(from: source.tracks, query: request.query,
                                                                sort: request.sort, ascending: request.ascending)
                try Task.checkCancellation()
                results = result
            } catch is CancellationError {
                return
            } catch {
                Log.sync.error("Unable to prepare tracks: \(String(describing: error))")
            }
        }
    }

    private func trackList(scroll: ScrollViewProxy) -> some View {
        GeometryReader { viewport in
            ScrollView {
                LazyVStack(spacing: 0) {
                    searchField
                        .frame(height: max(44, searchHeight))
                        .padding(.top, 8)
                        .mask {
                            GeometryReader { field in
                                let covered = viewport.frame(in: .global).minY - field.frame(in: .global).minY
                                Rectangle().padding(.top, min(max(covered, 0), field.size.height))
                            }
                        }
                        .allowsHitTesting(initialPositionReady && searchInViewport)
                        .accessibilityHidden(!initialPositionReady || !searchInViewport)
                        .id(HeaderRow.search)

                    VStack(spacing: 0) {
                        if let results, !results.trackIDs.isEmpty {
                            playbackActions(results.trackIDs).padding(.vertical, 8)
                        } else {
                            statusRow.frame(maxWidth: .infinity)
                        }
                    }
                    .accessibilityAction(named: Text("library_search")) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            scroll.scrollTo(HeaderRow.search, anchor: .top)
                        }
                    }
                    .id(HeaderRow.results)

                    if let results, !results.trackIDs.isEmpty {
                        ForEach(results.sections) { section in
                            ForEach(section.tracks) { track in
                                trackRow(track, trackIDs: results.trackIDs)
                                    .padding(.trailing, section.label == nil ? 0 : 4)
                                    .padding(.vertical, 5)
                                    .overlay(alignment: .bottom) { Divider().padding(.leading, 56) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: viewport.size.height + searchSlotHeight, alignment: .top)
            }
            .scrollTargetBehavior(LibraryTrackSearchSnap(drag: searchDrag, slotHeight: searchSlotHeight,
                                                         searchActive: !query.isEmpty || searchFocused))
            .scrollBounceBehavior(.always)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .scrollEdgeEffectHidden(!scrolledPastPlaybackActions, for: .top)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.containerSize.height > 0 && geometry.contentSize.height >= geometry.containerSize.height
            } action: { _, laidOut in
                guard laidOut, !didSetInitialPosition else { return }
                didSetInitialPosition = true
                scroll.scrollTo(HeaderRow.results, anchor: .top)
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting {
                    let offset = context.geometry.contentOffset.y + context.geometry.contentInsets.top
                    searchDrag.offset = offset
                    searchDrag.startedOpen = offset < searchSlotHeight / 2
                    searchDrag.isActive = true
                } else if phase == .idle || phase == .animating {
                    searchDrag.isActive = false
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                searchDrag.offset = offset
                if !initialPositionReady, offset >= searchSlotHeight - 1 {
                    initialPositionReady = true
                }

                let searchVisible = offset < searchSlotHeight - 1
                if searchInViewport != searchVisible {
                    searchInViewport = searchVisible
                }

                let scrolled = offset > searchSlotHeight + 1
                if scrolledPastPlaybackActions != scrolled {
                    scrolledPastPlaybackActions = scrolled
                }
            }
            .opacity(initialPositionReady ? 1 : 0)
        }
    }

    private var searchSlotHeight: CGFloat { max(44, searchHeight) + 8 }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(colors.textMuted)
                .accessibilityHidden(true)
            TextField("library_search", text: $query)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { searchFocused = false }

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

    private func playbackActions(_ ids: [String]) -> some View {
        HStack(spacing: 8) {
            Button {
                playback?.play(ids)
            } label: {
                playbackLabel("player_play", symbol: "play.fill")
            }
            Button {
                playback?.shuffle(ids)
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

    private var sortMenu: some View {
        Menu {
            Picker(selection: $sort) {
                ForEach(LibraryTrackSort.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            } label: {
                Text("sort_by")
            }
            .pickerStyle(.inline)

            Button(ascending ? "sort_order_asc" : "sort_order_desc",
                   systemImage: ascending ? "arrow.up" : "arrow.down") {
                ascending.toggle()
            }
        } label: {
            Label("sort_by", systemImage: "line.3.horizontal.decrease")
        }
        .menuOrder(.fixed)
        .tint(colors.textMain)
    }

    @ViewBuilder private var statusRow: some View {
        if loadFailed {
            ContentUnavailableView("library_tracks_load_error", systemImage: "exclamationmark.triangle")
        } else if results == nil {
            ProgressView().padding()
        } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView("tracks_empty_title", systemImage: "music.note")
        } else {
            ContentUnavailableView.search(text: query)
        }
    }

    private func trackRow(_ track: LibraryTrack, trackIDs: [String]) -> some View {
        HStack(spacing: 0) {
            Button {
                guard let index = trackIDs.firstIndex(of: track.id) else { return }
                playback?.play(trackIDs, startIndex: index)
            } label: {
                HStack(spacing: 12) {
                    ArtworkCard(url: track.artworkURL, maxPixelSize: 160, cornerRadius: 8, placeholderSize: 20)
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.body.weight(.semibold)).foregroundStyle(colors.textMain)
                        Text(track.artists).font(.subheadline).foregroundStyle(colors.textMuted)
                    }
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Menu {
                Button("track_context_play_next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    playback?.playNext([track.id])
                }
                Button("track_context_add_to_queue", systemImage: "text.append") {
                    playback?.append([track.id])
                }
            } label: {
                Label("track_row_more_options", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(colors.textMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel(Text("track_row_more_options"))
        }
    }

    private struct Source {
        let id = UUID()
        let revision: Int
        let tracks: [LibraryTrack]
    }

    private struct Request: Equatable {
        let sourceID: UUID?
        let query: String
        let sort: LibraryTrackSort
        let ascending: Bool
    }

    private enum HeaderRow {
        case search, results
    }
}

final class LibraryTrackSearchDrag {
    var offset: CGFloat = 0
    var startedOpen = false
    var isActive = false
}

struct LibraryTrackSearchSnap: ScrollTargetBehavior {
    let drag: LibraryTrackSearchDrag
    let slotHeight: CGFloat
    let searchActive: Bool

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard drag.isActive, !searchActive else { return }
        if drag.offset < slotHeight {
            let open = Self.opens(offset: drag.offset, slotHeight: slotHeight, wasOpen: drag.startedOpen)
            target.rect.origin.y = open ? 0 : slotHeight
        } else if target.rect.minY < slotHeight {
            target.rect.origin.y = slotHeight
        }
    }

    static func opens(offset: CGFloat, slotHeight: CGFloat, wasOpen: Bool) -> Bool {
        let dragDistance = wasOpen ? offset : slotHeight - offset
        return dragDistance >= 48 ? !wasOpen : wasOpen
    }
}

private struct LibraryTrackIndex: View {
    let sections: [LibraryTrackResults.Section]
    let jump: (String) -> Void
    @Environment(\.airmedyColors) private var colors
    @State private var lastDraggedIndex: Int?
    @State private var feedback = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        GeometryReader { geometry in
            let rowHeight = min(16, geometry.size.height / CGFloat(sections.count))

            VStack(spacing: 0) {
                ForEach(sections) { section in
                    if let label = section.label, let track = section.tracks.first {
                        Button { jump(track.id) } label: {
                            Text(verbatim: label)
                                .font(.caption2.weight(.semibold))
                                .minimumScaleFactor(0.65)
                                .frame(maxWidth: .infinity)
                                .frame(height: rowHeight)
                                .contentShape(.rect)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(colors.primary)
            .contentShape(.rect)
            .highPriorityGesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard rowHeight > 0 else { return }
                    let index = min(max(Int(value.location.y / rowHeight), 0), sections.count - 1)
                    guard index != lastDraggedIndex, let track = sections[index].tracks.first else { return }
                    if lastDraggedIndex != nil {
                        feedback.impactOccurred()
                    }
                    feedback.prepare()
                    lastDraggedIndex = index
                    jump(track.id)
                }
                .onEnded { _ in lastDraggedIndex = nil })
            .frame(maxHeight: .infinity)
        }
        .frame(width: 20)
    }
}
