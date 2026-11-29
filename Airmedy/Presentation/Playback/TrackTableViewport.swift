import AppKit
import ImageIO
import SwiftUI

struct TrackTableViewport: View {
    let tracks: [Track]
    let columns: [TrackColumn]
    let widths: [TrackColumn: CGFloat]
    let width: CGFloat
    let viewport: CGFloat
    let offset: CGFloat
    let rowHeight: CGFloat
    let compact: Bool
    var showsArtwork = true
    let library: LibraryService?
    let currentID: String?
    let playing: Bool
    var reduceMotion = false
    let favoritePending: Set<String>
    let palette: ThemePalette
    let locale: Locale
    let play: (String) -> Void
    let toggleFavorite: (String) -> Void
    let open: (SidebarDestination) -> Void
    var showContextMenu: ((Track, [Track], CGPoint) -> Void)? = nil
    var showTransientContextMenu: ((Track, CGPoint, @escaping () -> Void) -> Void)?
    var gripWidth: CGFloat = 0
    var gripOpacity: CGFloat = 0.7
    var orderRevision = 0
    var move: ((Track, Track?, Track?) async -> Bool)?
    var revealsCurrent = false
    var revealRequest = 0
    var listeningMetrics: [String: ListeningInsights.RankedTrack]?
    var scrollPosition: LibraryScrollPosition<Track.ID>?

    @State private var artwork: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 4 * 1024 * 1024
        cache.countLimit = 256
        return cache
    }()

    struct CellConfiguration: Equatable {
        let columns: [TrackColumn]
        let widths: [TrackColumn: CGFloat]
        let compact: Bool
        let showsArtwork: Bool
        let library: LibraryService?
        let currentID: String?
        let playing: Bool
        let reduceMotion: Bool
        let favoritePending: Set<String>
        let theme: AppTheme
        let accent: Color
        let locale: Locale
        let listeningMetrics: [String: ListeningInsights.RankedTrack]?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.columns == rhs.columns && lhs.widths == rhs.widths && lhs.compact == rhs.compact &&
            lhs.showsArtwork == rhs.showsArtwork &&
            lhs.library === rhs.library && lhs.currentID == rhs.currentID && lhs.playing == rhs.playing &&
            lhs.reduceMotion == rhs.reduceMotion &&
            lhs.favoritePending == rhs.favoritePending && lhs.theme == rhs.theme &&
            lhs.accent == rhs.accent && lhs.locale == rhs.locale && lhs.listeningMetrics == rhs.listeningMetrics
        }
    }

    var body: some View {
        VirtualTable(items: tracks, width: width, rowHeight: rowHeight,
                     appearance: NSAppearance(named: palette.theme == .light ? .aqua : .darkAqua),
                     configuration: cellConfiguration, scrollsVertically: listeningMetrics == nil,
                     verticalIndicatorTrailingInset: max(0, width - offset - viewport),
                     selectionBackground: LibraryTableStyle.selection(palette),
                     alternatingRowBackground: LibraryTableStyle.alternating(palette),
                     primaryAction: { play($0.id) }, showContextMenu: showContextMenu,
                     showTransientContextMenu: showTransientContextMenu,
                     selectsOnClick: showTransientContextMenu == nil,
                     currentItemID: revealsCurrent ? currentID : nil, revealRequest: revealRequest,
                     followsCurrentItem: revealsCurrent,
                     scrollPosition: scrollPosition,
                     moveBackground: NSColor(palette.background), orderRevision: orderRevision,
                     move: move, reorderGrip: \.reorderGrip,
                     makeCell: { _ in TrackNativeRow() }, layoutCell: { $0.positionPinnedColumns(self) }) { cell, track, index in
            cell.configure(self, track: track, index: index, cache: artwork)
            cell.activate = { [weak cell] column in
                switch column {
                case .number: play(track.id)
                case .favorite: toggleFavorite(track.id)
                case .album:
                    if let id = track.albumID { open(.album(id, track.albumTitle)) }
                case .actions:
                    if let button = cell?.button(.actions), let window = button.window {
                        let anchor = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.minY), to: nil)
                        showContextMenu?(track, [track], window.convertPoint(toScreen: anchor))
                    }
                default: break
                }
            }
        }
    }

    var cellConfiguration: CellConfiguration {
        CellConfiguration(columns: columns, widths: widths, compact: compact, showsArtwork: showsArtwork,
                          library: library, currentID: currentID, playing: playing, reduceMotion: reduceMotion,
                          favoritePending: favoritePending, theme: palette.theme, accent: palette.accent, locale: locale,
                          listeningMetrics: listeningMetrics)
    }
}

final class TrackNativeRow: NSTableCellView {
    private static let gripIcon: NSImage? = {
        let image = NSImage(resource: .gripVertical).copy() as? NSImage
        image?.size = NSSize(width: 16, height: 16)
        return image
    }()
    private static let actionsIcon = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
    private let middle = NSView()
    private let artwork = NSImageView()
    private let placeholder = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
    private var labels: [TrackColumn: NSTextField] = [:]
    private var buttons: [TrackColumn: NSButton] = [:]
    private var linkControls: [(link: LibraryTableLinkButton, separator: TrackLinkSeparator, destination: SidebarDestination)] = []
    private var openLink: ((SidebarDestination) -> Void)?
    private var artworkKey = ""
    private var loadedArtwork = false
    private var artworkTask: Task<Void, Never>?
    private var playingBars: TrackPlayingBars?
    private var rowNumber: String?
    private var numberColors = (normal: NSColor.secondaryLabelColor, play: NSColor.controlAccentColor)
    private var hovered = false
    private(set) var reorderGrip: VirtualTableReorderGrip?
    var activate: ((TrackColumn) -> Void)?
    var bottomBorderColor: NSColor? {
        didSet { if oldValue != bottomBorderColor { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                      owner: self))
        middle.wantsLayer = true
        middle.layer?.masksToBounds = true
        addSubview(middle)
        middle.addSubview(artwork)
        artwork.image = placeholder
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.wantsLayer = true
        artwork.layer?.cornerRadius = 8
        artwork.layer?.borderWidth = 1
        artwork.layer?.masksToBounds = true
        artwork.setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let bottomBorderColor else { return }
        bottomBorderColor.setFill()
        let y = isFlipped ? bounds.maxY - 1 : bounds.minY
        NSRect(x: bounds.minX, y: y, width: bounds.width, height: 1).fill()
    }

    func button(_ column: TrackColumn) -> NSButton? { buttons[column] }

    private func control(_ column: TrackColumn) -> NSButton {
        if let control = buttons[column] { return control }
        let control: NSButton = column == .album ? LibraryTableLinkButton() : NSButton()
        control.title = ""
        control.target = self
        control.action = #selector(click)
        control.isBordered = false
        control.lineBreakMode = .byTruncatingTail
        control.setButtonType(.momentaryChange)
        buttons[column] = control
        if column == .number { addSubview(control) }
        else { middle.addSubview(control) }
        return control
    }

    @objc private func click(_ button: NSButton) {
        if let column = buttons.first(where: { $0.value === button })?.key { activate?(column) }
    }

    private func label(_ column: TrackColumn) -> NSTextField {
        if let label = labels[column] { return label }
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        labels[column] = label
        middle.addSubview(label)
        return label
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        rowNumber = nil
        hovered = false
        updateNumberControl()
        configurePlayingBars(color: nil, playing: false, reduceMotion: false)
        cancelArtwork()
        for case let link as LibraryTableLinkButton in buttons.values { link.resetHover() }
        for control in linkControls { control.link.resetHover() }
        openLink = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setHovered(false) }
        playingBars?.updateMotion(visible: window != nil)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }

    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        updateNumberControl()
    }

    private func updateNumberControl() {
        guard let number = buttons[.number] else { return }
        let showsPlay = hovered && rowNumber != nil
        number.title = showsPlay ? "" : rowNumber ?? ""
        number.image = showsPlay ? LibraryTableStyle.playIcon : nil
        number.imagePosition = showsPlay ? .imageOnly : .noImage
        number.contentTintColor = showsPlay ? numberColors.play : numberColors.normal
    }

    func cancelArtwork() {
        artworkTask?.cancel()
        artworkTask = nil
    }

    func positionPinnedColumns(_ input: TrackTableViewport) {
        let numberWidth = input.widths[.number, default: LibraryTableStyle.numberWidth]
        let left = numberWidth + input.gripWidth
        let height = input.rowHeight
        middle.frame = NSRect(x: input.offset + left, y: 0,
                              width: max(0, input.viewport - left), height: height)
        middle.bounds.origin.x = input.offset
        control(.number).frame = NSRect(x: input.offset + input.gripWidth, y: 0, width: numberWidth, height: height)
        playingBars?.position = CGPoint(x: numberWidth / 2, y: height / 2)
        if input.gripWidth > 0, reorderGrip == nil {
            let grip = VirtualTableReorderGrip()
            grip.image = Self.gripIcon
            grip.imageScaling = .scaleNone
            grip.setAccessibilityElement(true)
            grip.setAccessibilityRole(.image)
            addSubview(grip)
            reorderGrip = grip
        }
        if let grip = reorderGrip {
            grip.alphaValue = input.gripOpacity
            grip.frame = NSRect(x: input.offset, y: 0, width: input.gripWidth, height: height)
            grip.isHidden = input.gripWidth == 0
        }
    }

    func configure(_ input: TrackTableViewport, track: Track, index: Int,
                   cache: NSCache<NSString, CGImage>) {
        let height = input.rowHeight
        let tint = NSColor(input.palette.accent)
        let foreground = NSColor(input.palette.text)
        let muted = NSColor(input.palette.muted)
        reorderGrip?.contentTintColor = muted
        reorderGrip?.setAccessibilityLabel(track.tableTitle)
        let number = control(.number)
        number.font = LibraryTableStyle.indexFont
        let current = input.currentID == track.id
        let indexLabel = (index + 1).formatted(.number.locale(input.locale))
        rowNumber = current ? nil : indexLabel
        numberColors = (muted, tint)
        updateNumberControl()
        configurePlayingBars(color: current ? tint : nil, playing: input.playing, reduceMotion: input.reduceMotion)
        number.setAccessibilityLabel(String(localized: "track_table.play", locale: input.locale))
        number.setAccessibilityValue(indexLabel)
        for (column, label) in labels { label.isHidden = !input.columns.contains(column) }
        for (column, control) in buttons where !column.required { control.isHidden = !input.columns.contains(column) }
        openLink = input.open
        artwork.layer?.borderColor = NSColor(input.palette.separator).cgColor
        let showsArtwork = input.showsArtwork && !input.compact
        artwork.isHidden = !showsArtwork
        let key = showsArtwork ? track.artworkKey : ""
        updateArtwork(key: key, library: input.library, cache: cache)
        var x: CGFloat = 0
        var usedLinks = 0
        for column in input.columns {
            let width = input.widths[column, default: column.minimum]
            let inset = LibraryTableStyle.cellInset
            var frame = NSRect(x: x + inset, y: 0, width: max(0, width - 2 * inset), height: height)
            x += width
            if column == .title && showsArtwork {
                let size = LibraryTableStyle.artworkSize
                artwork.frame = NSRect(x: frame.minX, y: (height - size) / 2, width: size, height: size)
                frame.origin.x += LibraryTableStyle.artworkTitleInset
                frame.size.width = max(0, frame.width - LibraryTableStyle.artworkTitleInset)
            }
            let links = destinations(for: column, track: track)
            if !links.isEmpty {
                labels[column]?.isHidden = true
                configureLinks(links, in: frame, foreground: foreground, primary: tint, usedLinks: &usedLinks)
            } else if column == .actions {
                let button = control(column)
                button.isHidden = false
                button.frame = frame
                button.image = Self.actionsIcon
                button.imagePosition = .imageOnly
                button.contentTintColor = muted
                button.setAccessibilityLabel(String(localized: "track_table.actions", locale: input.locale))
            } else if column == .favorite || (column == .album && track.albumID != nil) {
                labels[column]?.isHidden = true
                let button = control(column)
                button.isHidden = false
                button.alignment = .left
                button.font = LibraryTableStyle.font()
                button.contentTintColor = column == .favorite && track.isFavorite ? tint : foreground
                button.title = column == .favorite ? "" : value(column, track, locale: input.locale)
                if let link = button as? LibraryTableLinkButton {
                    link.fitTitle(in: frame)
                    link.setColors(normal: foreground, hover: tint)
                } else {
                    button.frame = frame
                }
                button.image = column == .favorite
                    ? NSImage(systemSymbolName: track.isFavorite ? "star.fill" : "star", accessibilityDescription: nil) : nil
                button.isEnabled = column != .favorite || (input.library != nil && !input.favoritePending.contains(track.id))
                if column == .favorite {
                    button.imagePosition = .imageLeft
                    button.setAccessibilityLabel(track.isFavorite
                        ? String(localized: "context_menu.remove_from_favorites", locale: input.locale)
                        : String(localized: "context_menu.add_to_favorites", locale: input.locale))
                }
            } else {
                buttons[column]?.isHidden = true
                let label = label(column)
                label.isHidden = false
                label.stringValue = value(column, track, locale: input.locale, metrics: input.listeningMetrics?[track.id])
                label.font = LibraryTableStyle.font(title: column == .title)
                label.textColor = foreground
                label.alignment = column == .duration ? .right : .left
                let labelHeight = LibraryTableStyle.labelHeight
                label.frame = NSRect(x: frame.minX, y: (height - labelHeight) / 2, width: frame.width, height: labelHeight)
            }
        }
        for control in linkControls.dropFirst(usedLinks) {
            control.link.resetHover()
            control.link.isHidden = true
            control.separator.isHidden = true
        }
    }

    private func configurePlayingBars(color: NSColor?, playing: Bool, reduceMotion: Bool) {
        if playingBars == nil, color != nil {
            let number = control(.number)
            number.wantsLayer = true
            let indicator = TrackPlayingBars(flipped: true)
            indicator.position = CGPoint(x: number.bounds.midX, y: number.bounds.midY)
            number.layer?.addSublayer(indicator)
            playingBars = indicator
        }
        playingBars?.configure(color: color, playing: playing, reduceMotion: reduceMotion, visible: window != nil)
    }

    private func destinations(for column: TrackColumn, track: Track) -> [(name: String, destination: SidebarDestination)] {
        switch column {
        case .artist, .albumArtist:
            let artists = column == .artist ? track.artists : track.albumArtists
            return artists.filter { !$0.id.isEmpty }.map { ($0.name, .artist($0.id, $0.name)) }
        case .genre:
            return track.genres.filter { !$0.id.isEmpty }.map { ($0.name, .genre($0.id, $0.name)) }
        case .composer:
            return track.composers.filter { !$0.id.isEmpty }.map { ($0.name, .composer($0.id, $0.name)) }
        default:
            return []
        }
    }

    private func configureLinks(_ links: [(name: String, destination: SidebarDestination)], in frame: NSRect,
                                foreground: NSColor, primary: NSColor, usedLinks: inout Int) {
        let font = LibraryTableStyle.font()
        let separatorWidth = (", " as NSString).size(withAttributes: [.font: font]).width
        var x = frame.minX

        for (index, entry) in links.enumerated() {
            let separator = index == 0 ? 0 : separatorWidth
            let available = frame.maxX - x - separator
            guard available >= 8 else { break }
            if linkControls.count == usedLinks {
                let link = LibraryTableLinkButton()
                link.isBordered = false
                link.alignment = .left
                link.lineBreakMode = .byTruncatingTail
                link.target = self
                link.action = #selector(clickLink)
                link.tag = usedLinks
                let punctuation = TrackLinkSeparator()
                middle.addSubview(link)
                middle.addSubview(punctuation)
                linkControls.append((link, punctuation, entry.destination))
            }
            let control = linkControls[usedLinks]
            if control.destination != entry.destination {
                control.link.resetHover()
                linkControls[usedLinks].destination = entry.destination
            }
            usedLinks += 1
            control.separator.isHidden = index == 0
            if index > 0 {
                control.separator.color = foreground
                control.separator.frame = NSRect(x: x, y: frame.midY - 8.5, width: separator, height: 17)
                x += separator
            }
            control.link.title = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            control.link.font = font
            control.link.setColors(normal: foreground, hover: primary)
            control.link.fitTitle(in: NSRect(x: x, y: frame.minY, width: available, height: frame.height))
            control.link.isHidden = false
            x = control.link.frame.maxX
        }
    }

    @objc private func clickLink(_ button: NSButton) {
        guard !button.isHidden else { return }
        openLink?(linkControls[button.tag].destination)
    }

    private func value(_ column: TrackColumn, _ track: Track, locale: Locale,
                       metrics: ListeningInsights.RankedTrack? = nil) -> String {
        func number(_ value: Int) -> String { value == 0 ? "" : value.formatted(.number.locale(locale)) }
        switch column {
        case .title: return track.tableTitle
        case .artist: return track.rawArtistNames
        case .duration: return Duration.seconds(track.duration).formatted(.time(pattern: .minuteSecond).locale(locale))
        case .album: return track.albumTitle
        case .year:
            let year = track.releaseYear
            return year == 0 ? "" : year.formatted(.number.grouping(.never).locale(locale))
        case .releaseDate: return track.releaseDate
        case .originalDate: return track.originalDate
        case .genre: return track.rawGenreNames
        case .playCount: return (metrics?.plays ?? track.playCount).formatted(.number.locale(locale))
        case .listenedTime: return metrics.map { analyticsDuration($0.seconds, locale: locale) } ?? ""
        case .discNumber: return number(track.discNumber)
        case .trackNumber: return number(track.trackNumber)
        case .albumArtist: return track.rawAlbumArtistNames
        case .composer: return track.rawComposerNames
        case .dateAdded: return track.dateAdded?.formatted(.dateTime.year().month().day().locale(locale)) ?? ""
        default: return ""
        }
    }

    private func updateArtwork(key: String, library: LibraryService?, cache: NSCache<NSString, CGImage>) {
        if key != artworkKey {
            cancelArtwork()
            artworkKey = key
            loadedArtwork = false
            artwork.image = placeholder
        }
        guard !key.isEmpty, !loadedArtwork else { return }
        if let image = cache.object(forKey: key as NSString) {
            setArtwork(image)
            return
        }
        guard artworkTask == nil, let library else { return }
        artworkTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.artworkTask = nil } }
            guard let data = try? await library.artwork(for: key, size: .small),
                  !Task.isCancelled, let image = await Self.decode(data), !Task.isCancelled else { return }
            cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
            self?.setArtwork(image)
        }
    }

    private func setArtwork(_ image: CGImage) {
        artwork.image = NSImage(cgImage: image, size: NSSize(width: 32, height: 32))
        loadedArtwork = true
    }

    @concurrent private static func decode(_ data: Data) async -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

private final class TrackLinkSeparator: NSView {
    override var isFlipped: Bool { true }

    var color = NSColor.labelColor {
        didSet { if oldValue != color { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        ("," as NSString).draw(at: .zero, withAttributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: color,
        ])
    }
}

final class TrackPlayingBars: CALayer {
    private static let barMotion = "transform.scale.y"
    private static let barRise = "rise"
    private static let barRest: CGFloat = 0.3
    private static let barRhythms: [(start: CGFloat, peak: CGFloat, duration: CFTimeInterval)] = [
        (0.3, 0.8, 0.8), (1.0, 0.4, 0.6), (0.6, 0.9, 0.7),
    ]
    private var animatesPlayingBars = false

    init(flipped: Bool) {
        super.init()
        bounds = CGRect(x: 0, y: 0, width: 10, height: 12)
        for index in Self.barRhythms.indices {
            let bar = CALayer()
            bar.bounds = CGRect(x: 0, y: 0, width: 2, height: 12)
            bar.anchorPoint = CGPoint(x: 0, y: flipped ? 1 : 0)
            bar.position = CGPoint(x: CGFloat(index * 4), y: flipped ? bounds.maxY : 0)
            bar.transform = CATransform3DMakeScale(1, Self.barRest, 1)
            addSublayer(bar)
        }
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(color: NSColor?, playing: Bool, reduceMotion: Bool, visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = color == nil
        if let color {
            for bar in sublayers ?? [] { bar.backgroundColor = color.cgColor }
        }
        CATransaction.commit()
        animatesPlayingBars = color != nil && playing && !reduceMotion
        updateMotion(visible: visible, settles: !playing && !reduceMotion)
    }

    func updateMotion(visible: Bool, settles: Bool = false) {
        guard let bars = sublayers else { return }
        let visible = !isHidden && visible
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        for (bar, rhythm) in zip(bars, Self.barRhythms) {
            let running = bar.animation(forKey: Self.barMotion)
            if visible && animatesPlayingBars {
                guard !(running is CAKeyframeAnimation) else { continue }
                let rise = CABasicAnimation(keyPath: Self.barMotion)
                rise.fromValue = bar.presentation()?.transform.m22 ?? Self.barRest
                rise.toValue = rhythm.start
                rise.beginTime = bar.convertTime(CACurrentMediaTime(), from: nil)
                rise.duration = 0.22
                rise.timingFunction = ease
                bar.add(rise, forKey: Self.barRise)

                let animation = CAKeyframeAnimation(keyPath: Self.barMotion)
                animation.values = [rhythm.start, rhythm.peak, rhythm.start]
                animation.timingFunctions = [ease, ease]
                animation.beginTime = rise.beginTime + rise.duration
                animation.duration = rhythm.duration
                animation.repeatCount = .infinity
                bar.add(animation, forKey: Self.barMotion)
            } else if visible && settles {
                guard running is CAKeyframeAnimation else { continue }
                let animation = CABasicAnimation(keyPath: Self.barMotion)
                animation.fromValue = bar.presentation()?.transform.m22 ?? Self.barRest
                animation.toValue = Self.barRest
                animation.duration = 0.4
                animation.timingFunction = ease
                bar.removeAnimation(forKey: Self.barRise)
                bar.add(animation, forKey: Self.barMotion)
            } else {
                bar.removeAnimation(forKey: Self.barRise)
                bar.removeAnimation(forKey: Self.barMotion)
            }
        }
    }

}
