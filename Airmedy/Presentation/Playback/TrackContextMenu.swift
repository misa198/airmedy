import AppKit
import SwiftUI

struct CurrentTrackContextMenu: ViewModifier {
    @Environment(\.openTrackInfo) private var openTrackInfo
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presenter = LiquidGlassContextMenuPresenter()
    let player: PlaybackModel?
    let allowsFavorites: Bool
    let playlists: PlaylistService?
    var showsMainWindowActions = true
    let open: ((SidebarDestination) -> Void)?

    func body(content: Content) -> some View {
        content
            .overlay {
                if let player, player.tablePlayback.id != nil {
                    ContextClickTarget { point in
                        guard let track = player.snapshot.current else { return }
                        let actions = TrackContextMenu.Actions(track: track, selection: [track], model: player,
                                                               allowsFavorites: allowsFavorites, open: open,
                                                               openTrackInfo: openTrackInfo,
                                                               showsMainWindowActions: showsMainWindowActions,
                                                               showsRefreshLyrics: true)
                        TrackContextMenu.present(actions, playlists: playlists, createPlaylist: createPlaylist?.handler,
                                                 at: point, palette: palette, locale: locale, reduceMotion: reduceMotion,
                                                 using: presenter)
                    }
                    .accessibilityHidden(true)
                }
            }
            .onDisappear { presenter.closeImmediately() }
    }
}

struct TrackContextMenu: View {
    @State private var playlistItems: [LiquidGlassContextMenu.Item] = []
    let actions: Actions
    let playlists: PlaylistService?
    let createPlaylist: (() -> Void)?
    let close: () -> Void
    let findLyrics: () -> Void
    let editMetadata: () -> Void

    static func present(_ actions: Actions, playlists: PlaylistService?, createPlaylist: (([String]) -> Void)?, at point: CGPoint,
                        palette: ThemePalette, locale: Locale, reduceMotion: Bool,
                        using presenter: LiquidGlassContextMenuPresenter, onDismiss: (() -> Void)? = nil) {
        presenter.present(at: point, reduceMotion: reduceMotion, onDismiss: onDismiss) {
            TrackContextMenu(actions: actions, playlists: playlists, createPlaylist: createPlaylist.map { create in
                { [weak presenter] in
                    presenter?.afterDismiss { create(actions.selection.map(\.id)) }
                }
            }, close: { [weak presenter] in presenter?.close() }, findLyrics: { [weak presenter] in
                presenter?.afterDismiss { actions.model.findLyricsTrack = actions.track }
            }, editMetadata: { [weak presenter] in
                presenter?.afterDismiss { actions.model.editMetadataTrack = actions.track }
            })
                // The panel needs its own live SwiftUI environment for the system glass appearance.
                .environment(\.themePalette, palette)
                .environment(\.locale, locale)
                .preferredColorScheme(palette.theme.colorScheme)
        }
    }

    var body: some View {
        LiquidGlassContextMenuItems(items: actions.items(playlistItems: createItems + playlistItems,
                                                        playlists: playlists, findLyrics: findLyrics, editMetadata: editMetadata), close: close)
            .task { await loadPlaylists() }
    }

    private var createItems: [LiquidGlassContextMenu.Item] {
        guard actions.playlist == nil, playlists != nil, let createPlaylist else { return [] }
        return [.init(title: "sidebar.new_playlist", icon: "plus", action: createPlaylist)]
    }

    private func loadPlaylists() async {
        guard actions.playlist == nil, let playlists else { return }
        do {
            let manual = try await playlists.playlists().filter { !$0.isFavorites && !$0.isSmart }
            let membership = actions.group == nil && actions.selection.count == 1
                ? Set(try await playlists.playlistIDs(containing: actions.track.id)) : []
            guard !Task.isCancelled else { return }
            let ids = actions.selection.map(\.id)
            let model = actions.model
            let existing: [LiquidGlassContextMenu.Item] = manual.enumerated().map { index, playlist in
                let containsTrack = membership.contains(playlist.id)
                return .init(title: "\(playlist.name)", icon: "music.note.list",
                             dividerBefore: index == 0 && createPlaylist != nil, isSelected: containsTrack) {
                    model.changePlaylistMembership(playlists, id: playlist.id, trackIDs: ids,
                                                   removing: containsTrack)
                }
            }
            playlistItems = existing.isEmpty
                ? [.init(title: "context_menu.no_playlists", icon: "music.note.list", isEnabled: false,
                         dividerBefore: createPlaylist != nil)]
                : existing
        } catch {
            if !Task.isCancelled { actions.model.errorMessage = error.localizedDescription }
        }
    }

    struct Actions {
        let track: Track
        let selection: [Track]
        let model: PlaybackModel
        let allowsFavorites: Bool
        let open: ((SidebarDestination) -> Void)?
        let openTrackInfo: OpenTrackInfoAction?
        var isQueue = false
        var showsMainWindowActions = true
        var showsRefreshLyrics = false
        var playlist: Playlist?
        enum Group { case entity, album }
        var group: Group?

        private var multiple: Bool { group != nil || selection.count > 1 }
        func items(playlistItems: [LiquidGlassContextMenu.Item] = [], playlists: PlaylistService? = nil,
                   findLyrics: (() -> Void)? = nil, editMetadata: (() -> Void)? = nil)
            -> [LiquidGlassContextMenu.Item] {
            var items: [LiquidGlassContextMenu.Item] = []
            let isCurrent = track.id == model.tablePlayback.id
            if group == .album {
                items.append(.init(title: "player.play", icon: "play") {
                    model.playTableTracks(selection.map(\.id), start: track.id)
                })
                items.append(.init(title: "player.shuffle", icon: "shuffle") {
                    model.shuffleTableTracks(selection.map(\.id))
                })
            }
            if isQueue && !multiple && !isCurrent {
                items.append(.init(title: "context_menu.remove_from_queue", icon: "text.badge.xmark") {
                    if model.tablePlayback.id != track.id { model.remove(track.id) }
                })
            }
            if multiple || !isCurrent {
                let queued = Set(model.tableQueue.map(\.id))
                let toAppend = selection.map(\.id).filter { !queued.contains($0) }
                items.append(.init(title: "context_menu.play_next", icon: "text.line.first.and.arrowtriangle.forward") {
                    model.enqueueTableTracks(selection.map(\.id), next: true)
                })
                items.append(.init(title: "context_menu.add_to_queue", icon: "text.badge.plus", isEnabled: !toAppend.isEmpty,
                                   help: toAppend.isEmpty ? "context_menu.already_in_queue" : nil) {
                    model.enqueueTableTracks(toAppend, next: false)
                })
            }
            if !multiple && showsMainWindowActions {
                items.append(.init(title: "context_menu.track_info", icon: "info.circle",
                                   isEnabled: openTrackInfo != nil, dividerBefore: true) {
                    openTrackInfo?(track)
                })
            }
            if showsRefreshLyrics || isQueue {
                items.append(.init(title: "context_menu.refresh_lyrics", icon: "arrow.clockwise",
                                   isEnabled: model.canFindLyrics && isCurrent && !multiple,
                                   dividerBefore: !showsMainWindowActions) {
                    model.refreshLyrics(track.id)
                })
            }
            if !multiple && showsMainWindowActions {
                items.append(.init(title: "context_menu.find_lyrics", icon: "magnifyingglass",
                                   isEnabled: model.canFindLyrics && findLyrics != nil) { findLyrics?() })
            }
            if !multiple && model.snapshot.analysisEnabled {
                items.append(.init(title: "context_menu.start_mood_radio", icon: "dot.radiowaves.left.and.right",
                                   dividerBefore: true) {
                    model.startMoodRadio(track.id)
                })
            }
            if group != .entity {
                let removingFavorite = !multiple && track.isFavorite
                let eligible = (multiple ? selection.filter { !$0.isFavorite } : [track]).filter {
                    !model.favoritePending.contains($0.id)
                }
                items.append(.init(title: removingFavorite ? "context_menu.remove_from_favorites" : "context_menu.add_to_favorites",
                                   icon: removingFavorite ? "star.slash" : "star",
                                   isEnabled: allowsFavorites && !eligible.isEmpty, dividerBefore: true) {
                    eligible.forEach { model.setFavorite($0.id, to: !removingFavorite) }
                })
            }
            if playlist == nil {
                items.append(.init(title: "context_menu.add_to_playlist", icon: "music.note.list",
                                   isEnabled: !playlistItems.isEmpty, submenu: playlistItems))
            }
            if !multiple && showsMainWindowActions {
                let album: String? = track.albumID.flatMap { $0.isEmpty ? nil : $0 }
                items.append(.init(title: "context_menu.go_to_album", icon: "opticaldisc",
                                   isEnabled: album != nil && open != nil, dividerBefore: true) {
                    if let album { open?(.album(album, track.albumTitle)) }
                })
                let artists = track.artists.filter { !$0.id.isEmpty }
                let artistItems: [LiquidGlassContextMenu.Item] = artists.map { artist in
                    .init(title: "\(artist.name)", icon: "person") { open?(.artist(artist.id, artist.name)) }
                }
                items.append(.init(title: "context_menu.go_to_artist", icon: "person", isEnabled: !artists.isEmpty && open != nil,
                                   submenu: artistItems.count > 1 ? artistItems : [],
                                   action: artistItems.first?.action ?? {}))
                items.append(.init(title: "context_menu.edit_metadata", icon: "pencil",
                                   isEnabled: model.canEditMetadata, dividerBefore: true) {
                    if let editMetadata { editMetadata() }
                    else { model.editMetadataTrack = track }
                })
            }
            if !multiple {
                items.append(.init(title: "context_menu.show_in_explorer", icon: "folder",
                                   isEnabled: track.path.hasPrefix("/") && !track.path.contains("\0"),
                                   dividerBefore: !showsMainWindowActions) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: track.path, isDirectory: false)])
                })
            }
            if let playlist, !playlist.isFavorites, !playlist.isSmart, let playlists {
                items.append(.init(title: "context_menu.remove_from_playlist", icon: "trash",
                                   dividerBefore: true, role: .destructive) {
                    model.changePlaylistMembership(playlists, id: playlist.id, trackIDs: selection.map(\.id), removing: true)
                })
            }
            return items
        }
    }
}
