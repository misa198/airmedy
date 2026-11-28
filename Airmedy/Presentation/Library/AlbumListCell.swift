import AppKit
import SwiftUI

struct AlbumColumnWidths: Codable {
    var number: CGFloat?
    var columns: [AlbumColumn: CGFloat] = [:]
}

struct AlbumListLayout: Equatable {
    let columns: [AlbumColumn]
    let numberWidth: CGFloat
    let contentWidth: CGFloat
    private let widths: [AlbumColumn: CGFloat]

    init(width: CGFloat, columns: [AlbumColumn], preferred: AlbumColumnWidths = .init()) {
        self.columns = columns
        let numberWidth = max(LibraryTableStyle.numberWidth, preferred.number ?? 0)
        self.numberWidth = numberWidth
        var widths = Dictionary(uniqueKeysWithValues: columns.map { column in
            let initial = column == .dateAdded ? 138 : column.minimumWidth
            return (column, max(column.minimumWidth, preferred.columns[column] ?? initial))
        })
        let occupied = numberWidth + widths.values.reduce(0, +)
        let available = max(0, width - occupied)
        let flexible = columns.filter { ($0 == .title || $0 == .artist) && preferred.columns[$0] == nil }
        for column in flexible {
            let share: CGFloat = flexible.count == 1 ? 1 : (column == .title ? 0.65 : 0.35)
            widths[column, default: 0] += available * share
        }
        self.widths = widths
        contentWidth = max(width, occupied)
    }

    func width(for column: AlbumColumn) -> CGFloat {
        widths[column, default: column.minimumWidth]
    }
}

final class AlbumListCell: NSTableCellView {
    private let cover = NSImageView()
    private let titleButton = LibraryTableLinkButton()
    private let artistsButton = LibraryTableLinkButton()
    private let year = NSTextField(labelWithString: "")
    private let date = NSTextField(labelWithString: "")
    private let playButton = GridPlayButton()
    private let artwork = LibraryCellArtwork()
    private let placeholder = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
    private var openAlbum: (() -> Void)?
    private var openArtists: (() -> Void)?
    private var play: (() -> Void)?
    private var hovered = false
    private var playFocused = false
    private var rowNumber = ""
    private var numberColors = (normal: NSColor.secondaryLabelColor, accent: NSColor.controlAccentColor)

    var columns = AlbumListLayout(width: 0, columns: []) {
        didSet { if columns != oldValue { needsLayout = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self))
        for (button, action) in [(titleButton, #selector(showAlbum)), (artistsButton, #selector(showArtists)),
                                 (playButton, #selector(playAlbum))] {
            button.title = ""
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            button.target = self
            button.action = action
            addSubview(button)
        }
        for label in [year, date] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.font = LibraryTableStyle.font()
            addSubview(label)
        }
        playButton.font = LibraryTableStyle.indexFont
        for button in [titleButton, artistsButton] {
            button.alignment = .left
            button.cell?.lineBreakMode = .byTruncatingTail
        }
        titleButton.font = LibraryTableStyle.font(title: true)
        artistsButton.font = LibraryTableStyle.font()
        playButton.onFocus = { [weak self] focused in
            self?.playFocused = focused
            self?.updateHover()
        }
        cover.image = placeholder
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 8
        cover.layer?.borderWidth = 1
        cover.layer?.masksToBounds = true
        cover.setAccessibilityElement(false)
        addSubview(cover)
        updateHover()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        playButton.frame = NSRect(x: 0, y: 0, width: columns.numberWidth, height: bounds.height)
        let inset = LibraryTableStyle.cellInset
        let size = LibraryTableStyle.artworkSize
        cover.frame = NSRect(x: columns.numberWidth + inset, y: (bounds.height - size) / 2, width: size, height: size)
        var x = columns.numberWidth
        for (column, control) in [(AlbumColumn.title, titleButton as NSView), (.artist, artistsButton), (.year, year), (.dateAdded, date)] {
            let visible = columns.columns.contains(column)
            control.isHidden = !visible
            guard visible else { continue }
            let width = columns.width(for: column)
            let titleInset = column == .title && !cover.isHidden ? LibraryTableStyle.artworkTitleInset : 0
            let available = NSRect(x: x + inset + titleInset, y: 0,
                                   width: max(0, width - 2 * inset - titleInset), height: bounds.height)
            if let link = control as? LibraryTableLinkButton {
                link.fitTitle(in: available)
            } else {
                let height = LibraryTableStyle.labelHeight
                control.frame = NSRect(x: available.minX, y: (bounds.height - height) / 2, width: available.width, height: height)
            }
            x += width
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        endDisplay()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endDisplay() }
    }

    private func endDisplay() {
        artwork.cancel()
        openAlbum = nil
        openArtists = nil
        play = nil
        hovered = false
        titleButton.resetHover()
        artistsButton.resetHover()
        updateHover()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateHover()
    }

    private func updateHover() {
        let showsPlay = hovered || playFocused
        playButton.title = showsPlay ? "" : rowNumber
        playButton.image = showsPlay ? LibraryTableStyle.playIcon : nil
        playButton.imagePosition = showsPlay ? .imageOnly : .noImage
        playButton.contentTintColor = showsPlay ? numberColors.accent : numberColors.normal
    }

    func configure(_ album: Album, index: Int, compact: Bool, palette: ThemePalette, locale: Locale,
                   library: LibraryService, cache: NSCache<NSString, CGImage>,
                   open: @escaping (SidebarDestination) -> Void, play: @escaping () -> Void) {
        let title = album.displayTitle(locale: locale)
        let artists = album.artistNames
        let foreground = NSColor(palette.text)
        let accent = NSColor(palette.accent)
        titleButton.title = title
        titleButton.setColors(normal: foreground, hover: accent)
        titleButton.setAccessibilityIdentifier("albums.open.\(album.id)")
        artistsButton.title = artists.isEmpty ? String(localized: "library.unknown_artist", locale: locale) : artists
        artistsButton.setColors(normal: foreground, hover: accent)
        artistsButton.isEnabled = !album.artists.isEmpty
        openAlbum = { open(.album(album.id, title)) }
        openArtists = { [weak artistsButton] in artistsButton?.openAlbumArtists(album.artists, open: open) }
        self.play = play
        playButton.setAccessibilityLabel(String(localized: "track_table.play", locale: locale))
        playButton.setAccessibilityHelp(title)
        cover.isHidden = compact
        cover.layer?.borderColor = NSColor(palette.separator).cgColor
        rowNumber = (index + 1).formatted(.number.locale(locale))
        numberColors = (NSColor(palette.muted), accent)
        playButton.setAccessibilityValue(rowNumber)
        updateHover()
        let releaseYear = album.releaseYear
        year.stringValue = releaseYear > 0 ? releaseYear.formatted(.number.grouping(.never).locale(locale)) : ""
        date.stringValue = album.dateAdded?.formatted(.dateTime.year().month().day().locale(locale)) ?? ""
        for label in [year, date] { label.textColor = foreground }
        needsLayout = true
        artwork.load(compact ? "" : album.artworkKey, size: .small, library: library, cache: cache) { [weak self] image in
            guard let self else { return }
            cover.image = image.map { NSImage(cgImage: $0, size: .zero) } ?? placeholder
        }
    }

    @objc private func showAlbum() { openAlbum?() }
    @objc private func showArtists() { openArtists?() }
    @objc private func playAlbum() { play?() }
}
