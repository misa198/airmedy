import AppKit
import SwiftUI

struct QueueDrawer: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openTrackInfo) private var openTrackInfo
    @Environment(\.createPlaylistFromTracks) private var createPlaylist
    @State private var revealRequest = 0
    @State private var menu = LiquidGlassContextMenuPresenter()
    @State private var artwork: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 4 * 1024 * 1024
        cache.countLimit = 256
        return cache
    }()

    let player: PlaybackModel
    let library: LibraryService?
    let playlists: PlaylistService?
    let open: ((SidebarDestination) -> Void)?
    let close: () -> Void
    var isMiniPlayer = false

    private struct RowStyle: Equatable {
        let currentID: String?
        let playing: Bool
        let reduceMotion: Bool
        let theme: AppTheme
        let accent: Color
        let locale: Locale
    }

    var body: some View {
        let tracks = player.tableQueue
        let currentID = player.tablePlayback.id
        let revealButton = Button { revealRequest &+= 1 } label: {
            Label("player.scroll_to_current", systemImage: "scope")
                .frame(width: 24, height: 28, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(palette.muted)
        .help(Text("player.scroll_to_current"))
        .disabled(currentID == nil)
        .accessibilityIdentifier("queue.scrollToCurrent")
        VStack(spacing: 0) {
            if !isMiniPlayer {
                DrawerHeader(panel: .queue, count: tracks.count, moodRadioActive: player.snapshot.moodRadioActive, close: close) {
                    revealButton
                }
            } else {
                HStack(spacing: 8) {
                    Text("player.up_next")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.text)
                    if player.snapshot.moodRadioActive { MoodRadioIndicator() }
                    Spacer()
                    revealButton
                        .padding(.trailing, -5)
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(palette.separator.opacity(0.5))
                        .frame(height: 1)
                        .allowsHitTesting(false)
                }
            }
            if tracks.isEmpty {
                EmptyPlaceholder(systemImage: "music.note", message: "player.queue_empty")
                    .frame(maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    VirtualTable(items: tracks, width: geometry.size.width, rowHeight: 64,
                                 appearance: NSAppearance(named: palette.theme == .light ? .aqua : .darkAqua),
                                 configuration: RowStyle(currentID: currentID, playing: player.tablePlayback.playing,
                                                         reduceMotion: reduceMotion, theme: palette.theme,
                                                         accent: palette.accent, locale: locale),
                                 selectionBackground: LibraryTableStyle.selection(palette),
                                 primaryAction: { player.select($0.id) }, showTransientContextMenu: showContextMenu,
                                 activatesOnClick: true, currentItemID: currentID, revealRequest: revealRequest,
                                 moveBackground: NSColor(palette.background),
                                 orderRevision: player.tableQueueOrderRevision,
                                 move: { item, _, next in await player.move(item.id, before: next?.id) },
                                 makeCell: { _ in QueueNativeRow(trailingInset: 14) },
                                 layoutCell: { _ in }) { cell, track, index in
                        cell.configure(track, number: index + 1, isCurrent: track.id == currentID,
                                       playing: player.tablePlayback.playing, reduceMotion: reduceMotion,
                                       palette: palette, locale: locale, library: library, cache: artwork)
                    }
                }
            }
        }
        .onDisappear { menu.closeImmediately() }
    }

    private func showContextMenu(_ track: Track, at point: CGPoint, onDismiss: @escaping () -> Void) {
        let actions = TrackContextMenu.Actions(track: track, selection: [track], model: player,
                                               allowsFavorites: library != nil, open: open,
                                               openTrackInfo: openTrackInfo, isQueue: true,
                                               showsMainWindowActions: !isMiniPlayer)
        TrackContextMenu.present(actions, playlists: playlists, createPlaylist: createPlaylist?.handler,
                                 at: point, palette: palette, locale: locale, reduceMotion: reduceMotion,
                                 using: menu, onDismiss: onDismiss)
    }
}

struct MoodRadioIndicator: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        Image(systemName: "dot.radiowaves.left.and.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.accent)
            .accessibilityLabel(Text("player.mood_radio_active"))
            .accessibilityIdentifier("player.moodRadioActive")
            .help(Text("player.mood_radio_active"))
    }
}

final class QueueNativeRow: NSTableCellView {
    override var isFlipped: Bool { false }

    private let artwork = NSImageView()
    private let note = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
    private let artworkLoad = LibraryCellArtwork()
    private let title = NSTextField(labelWithString: "")
    private let artist = NSTextField(labelWithString: "")
    private let number = NSTextField(labelWithString: "")
    private let duration = NSTextField(labelWithString: "")
    private let marker = CALayer()
    private let playingBars = TrackPlayingBars(flipped: false)
    private let trailingInset: CGFloat
    private var hovered = false
    private var hoverFill = NSColor.clear

    init(trailingInset: CGFloat) {
        self.trailingInset = trailingInset
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(marker)
        layer?.addSublayer(playingBars)
        playingBars.isHidden = true
        artwork.wantsLayer = true
        artwork.layer?.masksToBounds = true
        artwork.layer?.cornerRadius = 8
        artwork.setAccessibilityElement(false)
        addSubview(artwork)
        for label in [title, artist, number, duration] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.font = .systemFont(ofSize: 12)
            addSubview(label)
        }
        title.font = .systemFont(ofSize: 14, weight: .medium)
        number.alignment = .right
        duration.alignment = .right
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                      owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let trailing = max(0, bounds.width - 50 - trailingInset)
        let textWidth = max(0, trailing - 74)
        marker.frame = NSRect(x: 0, y: 0, width: 2, height: bounds.height)
        artwork.frame = NSRect(x: 14, y: 12, width: 40, height: 40)
        title.frame = NSRect(x: 66, y: 31, width: textWidth, height: 18)
        artist.frame = NSRect(x: 66, y: 14, width: textWidth, height: 16)
        number.frame = NSRect(x: trailing, y: 34, width: 50, height: 16)
        playingBars.position = CGPoint(x: trailing + 42, y: 42)
        duration.frame = NSRect(x: trailing, y: 12, width: 50, height: 16)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
        playingBars.configure(color: nil, playing: false, reduceMotion: false, visible: false)
        number.isHidden = false
        artworkLoad.reset()
        displayArtwork(nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        playingBars.updateMotion(visible: window != nil)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateBackground()
    }

    func configure(_ track: Track, number index: Int, isCurrent: Bool, playing: Bool, reduceMotion: Bool,
                   palette: ThemePalette, locale: Locale,
                   library: LibraryService?, cache: NSCache<NSString, CGImage>) {
        let accent = NSColor(palette.accent)
        let normal = NSColor(palette.text)
        let muted = NSColor(palette.muted)
        let names = track.artists.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ")
        title.stringValue = track.tableTitle.isEmpty
            ? String(localized: LocalizedStringResource("library.unknown_title", locale: locale)) : track.tableTitle
        let artistName = names.isEmpty ? track.rawArtistNames : names
        artist.stringValue = artistName.isEmpty
            ? String(localized: LocalizedStringResource("library.unknown_artist", locale: locale)) : artistName
        number.stringValue = index.formatted(.number.locale(locale))
        number.isHidden = isCurrent
        playingBars.configure(color: isCurrent ? accent : nil, playing: playing,
                              reduceMotion: reduceMotion, visible: window != nil)
        duration.stringValue = Duration.seconds(track.duration).formatted(.time(pattern: .minuteSecond).locale(locale))
        title.textColor = normal
        artist.textColor = muted
        duration.textColor = muted
        number.textColor = muted.withAlphaComponent(0.6)
        artwork.contentTintColor = muted
        artwork.layer?.backgroundColor = normal.withAlphaComponent(0.05).cgColor
        marker.backgroundColor = accent.cgColor
        marker.isHidden = !isCurrent
        hoverFill = isCurrent ? .clear : normal.withAlphaComponent(0.04)
        updateBackground()
        if artwork.image == nil { displayArtwork(nil) }
        artworkLoad.load(track.artworkKey, size: .small, library: library, cache: cache) { [weak self] image in
            self?.displayArtwork(image)
        }
    }

    private func displayArtwork(_ image: CGImage?) {
        artwork.imageScaling = image == nil ? .scaleNone : .scaleProportionallyUpOrDown
        artwork.image = image.map { NSImage(cgImage: $0, size: .zero) } ?? note
    }

    private func updateBackground() {
        layer?.backgroundColor = (hovered ? hoverFill : .clear).cgColor
    }

    isolated deinit { artworkLoad.cancel() }
}
