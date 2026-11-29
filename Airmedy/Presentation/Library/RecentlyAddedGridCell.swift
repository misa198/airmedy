import AppKit
import ImageIO
import SwiftUI

extension VirtualGrid where Cell == RecentlyAddedGridCell {
    init(artworkItems: [Item], configuration: Configuration, scrollPosition: LibraryScrollPosition<Item.ID>? = nil,
         configureCell: @escaping (Cell, Item) -> Void) {
        self.init(items: artworkItems, minimumWidth: 180, horizontalGap: 24, verticalGap: 40, inset: 24,
                  itemHeight: { $0 + 68 }, configuration: configuration, scrollPosition: scrollPosition,
                  endDisplay: { $0.endDisplay() }, configureCell: configureCell)
    }
}

final class RecentlyAddedGridCell: NSCollectionViewItem {
    private let card = RecentlyAddedNativeCard()
    private let artworkLoader = LibraryCellArtwork()
    private lazy var mosaicLoaders = (0..<4).map { _ in LibraryCellArtwork() }
    private var coverTask: Task<Void, Never>?
    private var coverRequest: PlaylistCoverRequest?
    private var mosaic = [CGImage?](repeating: nil, count: 4)

    override func loadView() { view = card }

    override func prepareForReuse() {
        super.prepareForReuse()
        endDisplay()
    }

    func endDisplay() {
        artworkLoader.cancel()
        resetPlaylistCover()
        card.resetHover()
        card.context.open = nil
        card.openAlbumAction = nil
        card.openArtistsAction = nil
        card.clearPlayAction()
    }

    func showContextMenu() -> Bool {
        guard let window = card.window, let open = card.context.open, !card.visibleRect.isEmpty else { return false }
        let center = NSPoint(x: card.visibleRect.midX, y: card.visibleRect.midY)
        open(window.convertPoint(toScreen: card.convert(center, to: nil)))
        return true
    }

    func configure(track: Track, palette: ThemePalette, locale: Locale, library: LibraryService?,
                   artwork: NSCache<NSString, CGImage>, reduceMotion: Bool,
                   open: @escaping (SidebarDestination) -> Void,
                   play: @escaping () -> Void, accessibilityActions: [NSAccessibilityCustomAction],
                   context: @escaping (CGPoint) -> Void) {
        _ = view
        card.configure(track: track, palette: palette, locale: locale, reduceMotion: reduceMotion, play: play)
        if let id = track.albumID, !id.isEmpty {
            card.openAlbumAction = { open(.album(id, track.albumTitle)) }
        } else {
            card.openAlbumAction = nil
        }
        card.context.open = context
        card.setAccessibilityCustomActions(accessibilityActions)

        loadArtwork(track.artworkKey, library: library, cache: artwork)
    }

    func configure(album: Album, palette: ThemePalette, locale: Locale, library: LibraryService,
                   artwork: NSCache<NSString, CGImage>, reduceMotion: Bool,
                   open: @escaping (SidebarDestination) -> Void, play: @escaping () -> Void,
                   context: @escaping (CGPoint) -> Void) {
        _ = view
        let title = album.displayTitle(locale: locale)
        card.configure(title: title, artists: album.artistNames, albumTitle: "",
                       palette: palette, locale: locale, reduceMotion: reduceMotion, play: play)
        card.openAlbumAction = { open(.album(album.id, title)) }
        card.configureArtistLinks(album.artists, open: open)
        card.context.open = context
        card.setAccessibilityCustomActions([NSAccessibilityCustomAction(
            name: String(localized: "track_table.actions", locale: locale)
        ) { [weak self] in self?.showContextMenu() ?? false }])
        loadArtwork(album.artworkKey, library: library, cache: artwork)
    }

    func configure(playlist: Playlist, palette: ThemePalette, locale: Locale, library: LibraryService,
                   playlists: PlaylistService, cache: NSCache<NSString, CGImage>, reduceMotion: Bool,
                   preview: PlaylistCoverRequest, open: @escaping () -> Void, play: @escaping () -> Void,
                   context: @escaping (CGPoint) -> Void) {
        _ = view
        let title = playlist.displayName(locale: locale)
        let kind = playlist.isSmart ? String(localized: "library.smart_playlist", locale: locale)
                                   : String(localized: "library.playlist", locale: locale)
        card.configure(title: title, artists: kind, albumTitle: "", palette: palette, locale: locale,
                       reduceMotion: reduceMotion, play: play)
        card.configurePlaylist(symbol: playlist.symbol, title: title, open: open)
        card.context.open = context
        card.setAccessibilityCustomActions([NSAccessibilityCustomAction(
            name: String(localized: "track_table.actions", locale: locale)
        ) { [weak self] in self?.showContextMenu() ?? false }])

        guard preview != coverRequest else { return }
        resetPlaylistCover()
        coverRequest = preview
        coverTask = Task { [weak self] in
            guard let keys = try? await preview.keys(playlists: playlists), !Task.isCancelled,
                  let self, self.coverRequest == preview else { return }
            if keys.count == 4 {
                for (index, key) in keys.enumerated() {
                    self.mosaicLoaders[index].load(key, size: .medium, library: library, cache: cache) { [weak self] image in
                        guard let self else { return }
                        self.mosaic[index] = image
                        self.card.showMosaic(self.mosaic)
                    }
                }
            } else if let key = keys.first {
                self.mosaicLoaders[0].load(key, size: .medium, library: library, cache: cache) { [weak self] in
                    self?.card.image = $0
                }
            }
        }
    }

    private func resetPlaylistCover() {
        guard coverRequest != nil else { return }
        coverTask?.cancel()
        coverTask = nil
        coverRequest = nil
        for loader in mosaicLoaders { loader.reset() }
        mosaic = .init(repeating: nil, count: 4)
        card.showMosaic([])
        card.image = nil
    }

    private func loadArtwork(_ key: String, library: LibraryService?, cache: NSCache<NSString, CGImage>) {
        artworkLoader.load(key, size: .medium, library: library, cache: cache) { [weak self] in
            self?.card.image = $0
        }
    }
}

final class LibraryCellArtwork {
    private var key = ""
    private var task: Task<Void, Never>?
    private var loaded = false

    func cancel() {
        task?.cancel()
        task = nil
    }

    func reset() {
        cancel()
        key = ""
        loaded = false
    }

    func load(_ key: String, size: ArtworkSize, library: LibraryService?, cache: NSCache<NSString, CGImage>,
              display: @escaping (CGImage?) -> Void) {
        if self.key != key {
            cancel()
            self.key = key
            loaded = false
            display(nil)
        }
        guard !key.isEmpty, !loaded else { return }
        let cacheKey = (size == .medium ? key : "small:\(key)") as NSString
        if let image = cache.object(forKey: cacheKey) {
            loaded = true
            display(image)
            return
        }
        guard task == nil, let library else { return }
        task = Task { [weak self] in
            defer { if !Task.isCancelled { self?.task = nil } }
            guard let data = try? await library.artwork(for: key, size: size),
                  !Task.isCancelled, let image = await Self.decode(data),
                  !Task.isCancelled, let self, self.key == key else { return }
            cache.setObject(image, forKey: cacheKey, cost: image.bytesPerRow * image.height)
            loaded = true
            display(image)
        }
    }

    @concurrent static func decode(_ data: Data, maxPixelSize: Int = 500) async -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

private final class RecentlyAddedNativeCard: NSView {
    override var isFlipped: Bool { true }
    let context = ContextClickTarget.ClickView()
    private let cover = NSView()
    private let artwork = CALayer()
    private let coverImage = CALayer()
    private var mosaicLayers: [CALayer] = []
    private let scrim = CALayer()
    private let placeholder = CALayer()
    private var coverSymbol: String?
    private let play = GridPlayButton()
    private let title = NSTextField(labelWithString: "")
    private let artist = NSTextField(labelWithString: "")
    private let album = NSTextField(labelWithString: "")
    private let artistIcon = NSImageView()
    private let albumIcon = NSImageView()
    private let albumButton = GridAlbumButton()
    private let artistsButton = NSButton()
    var openArtistsAction: (() -> Void)? {
        didSet { artistsButton.isHidden = openArtistsAction == nil }
    }
    var openAlbumAction: (() -> Void)? {
        didSet { albumButton.isHidden = openAlbumAction == nil }
    }
    private var playAction: (() -> Void)?
    private var hovering = false
    private var playFocused = false
    private var reduceMotion = false

    var image: CGImage? {
        didSet {
            coverImage.contents = image
            placeholder.isHidden = image != nil || mosaicLayers.contains { $0.contents != nil }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(cover)
        cover.setAccessibilityElement(false)
        play.title = ""
        play.isBordered = false
        play.setButtonType(.momentaryChange)
        play.target = self
        play.action = #selector(playTrack)
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 14
        cover.layer?.masksToBounds = true
        // Keep the zoom pivot on a layer whose geometry AppKit does not manage.
        cover.layer?.addSublayer(artwork)
        coverImage.contentsGravity = .resizeAspectFill
        artwork.addSublayer(coverImage)
        scrim.zPosition = 1
        cover.layer?.addSublayer(scrim)
        cover.layer?.borderWidth = 1
        artwork.addSublayer(placeholder)
        placeholder.bounds.size = CGSize(width: 50, height: 50)
        setCoverSymbol("music.note")
        play.wantsLayer = true
        play.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .medium))
        play.imageScaling = .scaleNone
        play.onFocus = { [weak self] focused in
            self?.playFocused = focused
            self?.updateHover()
        }
        title.lineBreakMode = .byTruncatingTail
        title.font = .systemFont(ofSize: 14, weight: .medium)
        addSubview(title)
        for label in [artist, album] {
            label.lineBreakMode = .byTruncatingTail
            label.font = .systemFont(ofSize: 12)
            addSubview(label)
        }
        artistIcon.image = NSImage(systemSymbolName: "person", accessibilityDescription: nil)
        albumIcon.image = NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: nil)
        for icon in [artistIcon, albumIcon] {
            icon.setAccessibilityElement(false)
            addSubview(icon)
        }
        albumButton.title = ""
        albumButton.isBordered = false
        albumButton.setButtonType(.momentaryChange)
        albumButton.focusRingType = .exterior
        albumButton.isHidden = true
        albumButton.target = self
        albumButton.action = #selector(openTrackAlbum)
        addSubview(albumButton)
        artistsButton.title = ""
        artistsButton.isBordered = false
        artistsButton.isHidden = true
        artistsButton.target = self
        artistsButton.action = #selector(openArtists)
        addSubview(artistsButton)
        addSubview(play)
        addSubview(context)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
        updateHover(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        super.layout()
        let width = bounds.width
        cover.frame = NSRect(x: 0, y: 0, width: width, height: width)
        let playFrame = NSRect(origin: playOrigin, size: NSSize(width: 40, height: 40))
        if play.frame != playFrame { play.frame = playFrame }
        artwork.bounds = cover.bounds
        artwork.position = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
        coverImage.frame = artwork.bounds
        layoutMosaic()
        placeholder.position = artwork.position
        scrim.frame = cover.bounds
        title.frame = NSRect(x: 0, y: width + 12, width: width, height: 18)
        artistIcon.frame = NSRect(x: 0, y: width + 34, width: 13, height: 15)
        albumIcon.frame = NSRect(x: 0, y: width + 51, width: 13, height: 15)
        artist.frame = NSRect(x: 17, y: width + 33, width: max(0, width - 17), height: 17)
        album.frame = NSRect(x: 17, y: width + 50, width: max(0, width - 17), height: 17)
        albumButton.frame = bounds
        artistsButton.frame = artist.frame
        context.frame = bounds
        NSAnimationContext.endGrouping()
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateHover()
    }

    func resetHover() {
        hovering = false
        updateHover(animated: false)
    }

    private func updateHover(animated: Bool = true) {
        guard let playLayer = play.layer else { return }
        let visible = hovering || playFocused
        let playOpacity: CGFloat = visible ? 1 : 0.001

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transition(artwork, "transform.scale", to: hovering && !reduceMotion ? 1.05 : 1, animated: animated)
        transition(scrim, "opacity", to: visible ? 1 : 0, animated: animated)
        transition(playLayer, "opacity", to: playOpacity, animated: animated)
        play.alphaValue = playOpacity
        CATransaction.commit()

        if animated && !reduceMotion && window != nil {
            let origin = playOrigin
            if play.frame.origin != origin {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = ArtworkCard.hoverDuration
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
                    play.animator().setFrameOrigin(origin)
                }
            }
        } else {
            playLayer.removeAnimation(forKey: "position")
            play.setFrameOrigin(playOrigin)
        }
    }

    private var playOrigin: NSPoint {
        let inset = (bounds.width - 40) / 2
        let offset: CGFloat = hovering || playFocused || reduceMotion ? 0 : 16
        return NSPoint(x: inset, y: inset + offset)
    }

    private func transition(_ layer: CALayer, _ keyPath: String, to value: CGFloat, animated: Bool) {
        let current = layer.value(forKeyPath: keyPath) as? CGFloat
        if animated && !reduceMotion && window != nil {
            guard current != value else { return }
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = layer.presentation()?.value(forKeyPath: keyPath) ?? current
            animation.toValue = value
            animation.duration = ArtworkCard.hoverDuration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            layer.add(animation, forKey: keyPath)
        } else {
            layer.removeAnimation(forKey: keyPath)
        }
        layer.setValue(value, forKeyPath: keyPath)
    }

    func configure(track: Track, palette: ThemePalette, locale: Locale, reduceMotion: Bool,
                   play: @escaping () -> Void) {
        let names = track.artists.isEmpty ? track.rawArtistNames : track.artists.map(\.name).joined(separator: ", ")
        configure(title: track.tableTitle, artists: names, albumTitle: track.albumTitle,
                  palette: palette, locale: locale, reduceMotion: reduceMotion, play: play)
        openArtistsAction = nil
    }

    func configure(title name: String, artists: String, albumTitle: String,
                   palette: ThemePalette, locale: Locale, reduceMotion: Bool, play: @escaping () -> Void) {
        let text = NSColor(palette.text)
        cover.layer?.backgroundColor = text.withAlphaComponent(0.05).cgColor
        cover.layer?.borderColor = NSColor(palette.separator).cgColor
        scrim.backgroundColor = NSColor(palette.background).withAlphaComponent(0.2).cgColor
        placeholder.backgroundColor = NSColor(palette.muted).cgColor
        self.play.diskColor = text
        self.play.contentTintColor = NSColor(palette.background)
        self.play.setAccessibilityLabel(String(localized: "player.play", locale: locale))
        self.play.setAccessibilityHelp(name)
        albumButton.setAccessibilityLabel(String(localized: "context_menu.go_to_album", locale: locale))
        albumButton.setAccessibilityHelp(albumTitle.isEmpty ? name : albumTitle)
        playAction = play
        title.stringValue = name
        title.textColor = text
        artist.stringValue = artists.isEmpty ? String(localized: "library.unknown_artist", locale: locale) : artists
        artist.textColor = text.withAlphaComponent(0.6)
        artistIcon.contentTintColor = text.withAlphaComponent(0.6)
        album.stringValue = albumTitle
        album.textColor = text.withAlphaComponent(0.48)
        album.isHidden = albumTitle.isEmpty
        albumIcon.isHidden = album.isHidden
        albumIcon.contentTintColor = text.withAlphaComponent(0.48)
        if self.reduceMotion != reduceMotion {
            self.reduceMotion = reduceMotion
            updateHover(animated: false)
        }
    }

    func configurePlaylist(symbol: String, title: String, open: @escaping () -> Void) {
        artistIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        setCoverSymbol(symbol)
        openArtistsAction = nil
        openAlbumAction = open
        albumButton.setAccessibilityLabel(title)
        albumButton.setAccessibilityHelp(nil)
    }

    private func setCoverSymbol(_ name: String) {
        guard coverSymbol != name else { return }
        coverSymbol = name
        let symbol = CALayer()
        symbol.frame = placeholder.bounds
        symbol.contentsGravity = .resizeAspect
        symbol.contents = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 50, weight: .regular))?
            .cgImage(forProposedRect: nil, context: nil, hints: nil)
        placeholder.mask = symbol
    }

    func showMosaic(_ images: [CGImage?]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if images.isEmpty {
            mosaicLayers.forEach { $0.removeFromSuperlayer() }
            mosaicLayers.removeAll()
        } else {
            if mosaicLayers.isEmpty {
                for _ in images {
                    let layer = CALayer()
                    layer.contentsGravity = .resizeAspectFill
                    layer.masksToBounds = true
                    artwork.addSublayer(layer)
                    mosaicLayers.append(layer)
                }
                layoutMosaic()
            }
            for (layer, image) in zip(mosaicLayers, images) { layer.contents = image }
        }
        placeholder.isHidden = image != nil || images.contains { $0 != nil }
    }

    private func layoutMosaic() {
        let side = artwork.bounds.width / 2
        for (index, layer) in mosaicLayers.enumerated() {
            layer.frame = CGRect(x: CGFloat(index % 2) * side, y: CGFloat(1 - index / 2) * side,
                                 width: side, height: side)
        }
    }

    func configureArtistLinks(_ artists: [Artist], open: @escaping (SidebarDestination) -> Void) {
        artistsButton.setAccessibilityLabel(artist.stringValue)
        openArtistsAction = artists.isEmpty ? nil : { [weak artistsButton] in
            artistsButton?.openAlbumArtists(artists, open: open)
        }
    }

    func clearPlayAction() { playAction = nil }

    @objc private func openArtists() { openArtistsAction?() }
    @objc private func openTrackAlbum() { openAlbumAction?() }
    @objc private func playTrack() { playAction?() }
}

private final class GridAlbumButton: NSButton {
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 3, dy: 3) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 14, yRadius: 14).fill()
    }
}

final class GridPlayButton: NSButton {
    var onFocus: ((Bool) -> Void)?
    var diskColor = NSColor.clear {
        didSet { if diskColor != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        diskColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
        super.draw(dirtyRect)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocus?(false) }
        return accepted
    }
}
