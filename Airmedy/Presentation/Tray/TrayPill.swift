import AppKit

/// Now Playing menu bar pill, ported from desktop `tray_pill_darwin.m`. It renders into
/// the status button image so AppKit can show and dim it on every menu bar. A 60 Hz
/// timer runs only while something animates (bars, transitions or overflowing text).
/// While playing, the bars follow the live output spectrum (low → high frequency);
/// metering is enabled only then, and the bars rest when no fresh audio arrives.
@MainActor
final class TrayPillRenderer {
    static let width: CGFloat = 162
    private static let barCount = 6
    /// Bars are 2 pt wide on a 3 pt pitch, ending 10 pt from the trailing edge.
    private static let barsWidth = CGFloat(barCount * 3 - 1)
    /// Trailing space reserved for the bars plus a 6 pt gap after the title.
    private static let trailing = 10 + barsWidth + 6
    private static let gap: CGFloat = 32
    private static let restTicks = 300

    private weak var button: NSStatusBarButton?
    private let spectrum: (any PlaybackSpectrum)?
    private var metering = false
    private var timer: Timer?
    private var title = "Airmedy"
    private var trackID: String?
    private var artwork: NSImage?
    private var playing = false
    private var appearance = NSAppearance(named: .aqua)!
    private var black = false

    private var heights = [CGFloat](repeating: 2, count: barCount)
    private var pauseFrom = [CGFloat](repeating: 2, count: barCount)
    private var pauseProgress: CGFloat = 1
    private var previousArtwork: NSImage?
    private var artworkFade: CGFloat = 1
    private var previousTitle: String?
    private var previousOffset: CGFloat = 0
    private var slideStart: TimeInterval = 0
    private var slide: CGFloat = 1
    private var offset: CGFloat = 0
    private var restTicks = TrayPillRenderer.restTicks
    /// Artwork bar gradient (vibrant → muted); nil ends use the label color.
    private var barStart: NSColor?
    private var barEnd: NSColor?
    /// Visible colors when the gradient last changed, blended out over 1.5 s.
    private var barFromStart: NSColor?
    private var barFromEnd: NSColor?
    private var barColorProgress: CGFloat = 1

    init(button: NSStatusBarButton, spectrum: (any PlaybackSpectrum)? = nil) {
        self.button = button
        self.spectrum = spectrum
        render()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        setMetering(false)
    }

    private func setMetering(_ enabled: Bool) {
        guard enabled != metering else { return }
        metering = enabled
        spectrum?.setMetering(enabled)
    }

    func setTheme(_ theme: AppTheme) {
        let appearance = NSAppearance(named: theme == .light ? .aqua : .darkAqua)!
        guard appearance.name != self.appearance.name || black != (theme == .black) else { return }
        self.appearance = appearance
        black = theme == .black
        render()
    }

    func update(title: String, artwork: NSImage?, trackID: String, playing: Bool,
                vibrant: String? = nil, muted: String? = nil) {
        var changed = false
        let reduceMotion = Self.reduceMotion
        let nextStart = vibrant.flatMap(TrayBarColors.color(hex:))
        let nextEnd = muted.flatMap(TrayBarColors.color(hex:))
        if nextStart != barStart || nextEnd != barEnd {
            // Continue from the color currently on screen if a change arrives mid-blend.
            appearance.performAsCurrentDrawingAppearance {
                let foreground = NSColor.labelColor, background = NSColor.controlBackgroundColor
                barFromStart = TrayBarColors.blend(from: barFromStart, to: barStart, progress: barColorProgress,
                                                   foreground: foreground, background: background)
                barFromEnd = TrayBarColors.blend(from: barFromEnd, to: barEnd, progress: barColorProgress,
                                                 foreground: foreground, background: background)
            }
            barStart = nextStart
            barEnd = nextEnd
            barColorProgress = reduceMotion ? 1 : 0
            if reduceMotion { barFromStart = nil; barFromEnd = nil }
            changed = true
        }
        if let last = self.trackID, last != trackID, !reduceMotion {
            previousTitle = self.title
            previousOffset = offset
            slide = 0
            slideStart = ProcessInfo.processInfo.systemUptime
            changed = true
        }
        self.trackID = trackID
        if title != self.title {
            self.title = title.isEmpty ? "Airmedy" : title
            offset = 0
            restTicks = Self.restTicks
            changed = true
        }
        // Artwork arrives asynchronously after a track change, so fade whenever it changes.
        if artwork !== self.artwork {
            if !reduceMotion {
                previousArtwork = self.artwork
                artworkFade = 0
            }
            self.artwork = artwork
            changed = true
        }
        if playing != self.playing {
            if self.playing {
                pauseFrom = heights
                pauseProgress = 0
            }
            self.playing = playing
            if reduceMotion {
                heights = playing ? staticHeights : [CGFloat](repeating: 2, count: Self.barCount)
                pauseProgress = 1
            }
            changed = true
        }
        setMetering(playing && !reduceMotion)
        guard changed else { return }
        render()
        scheduleIfNeeded()
    }

    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private var size: NSSize {
        NSSize(width: Self.width, height: max(button?.bounds.height ?? 22, 16))
    }

    private var font: NSFont {
        .systemFont(ofSize: min(11, max(6, size.height * 0.5)), weight: .medium)
    }

    private var titleWidth: CGFloat { size.width - Self.trailing - (16 + size.height * 0.7) }

    private var overflowing: Bool {
        (title as NSString).size(withAttributes: [.font: font]).width > titleWidth && !Self.reduceMotion
    }

    private var animating: Bool {
        (playing && !Self.reduceMotion) || pauseProgress < 1 || artworkFade < 1 || slide < 1 || barColorProgress < 1
            || overflowing
    }

    private func scheduleIfNeeded() {
        guard timer == nil, animating else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        let height = size.height
        let reduceMotion = Self.reduceMotion
        if playing {
            if reduceMotion {
                heights = staticHeights
            } else {
                setMetering(true)
                heights = TrayRules.barHeights(from: heights, levels: spectrum?.levels(count: Self.barCount),
                                               maxHeight: height * 0.62)
            }
        } else if pauseProgress < 1 {
            pauseProgress = reduceMotion ? 1 : min(1, pauseProgress + 1.0 / 24)
            let eased = Self.smooth(pauseProgress)
            for index in heights.indices { heights[index] = pauseFrom[index] + (2 - pauseFrom[index]) * eased }
        }
        if artworkFade < 1 {
            artworkFade = min(1, artworkFade + 1.0 / 24)
            if artworkFade == 1 { previousArtwork = nil }
        }
        if barColorProgress < 1 {
            barColorProgress = min(1, barColorProgress + 1.0 / 90)
            if barColorProgress == 1 { barFromStart = nil; barFromEnd = nil }
        }
        if slide < 1 {
            slide = min(1, CGFloat((ProcessInfo.processInfo.systemUptime - slideStart) / 0.3))
            if slide == 1 { previousTitle = nil }
        }
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        if slide == 1, overflowing {
            if restTicks > 0 {
                restTicks -= 1
            } else {
                offset += 20.0 / 60
                if offset >= textWidth + Self.gap {
                    offset = 0
                    restTicks = Self.restTicks
                }
            }
        } else {
            offset = 0
        }
        render()
        if !animating {
            timer?.invalidate()
            timer = nil
        }
    }

    private var staticHeights: [CGFloat] { [0.55, 0.85, 0.7, 1, 0.6, 0.75].map { size.height * 0.62 * $0 } }

    private static func smooth(_ value: CGFloat) -> CGFloat { value * value * (3 - 2 * value) }

    private func render() {
        guard let button else { return }
        let size = size
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return }
        // AppKit derives the drawing scale when it creates the context.
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance { draw(in: NSRect(origin: .zero, size: size)) }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        button.image = image
    }

    private func draw(in bounds: NSRect) {
        let height = bounds.height
        let midY = bounds.midY
        let artSize = height * 0.7
        let titleX = 16 + artSize
        let titleWidth = bounds.width - Self.trailing - titleX
        let barsX = bounds.width - 10 - Self.barsWidth
        let foreground = NSColor.labelColor
        (black ? NSColor.black : NSColor.controlBackgroundColor.withAlphaComponent(0.9)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: height / 2, yRadius: height / 2).fill()

        let artRect = NSRect(x: 9, y: midY - artSize / 2, width: artSize, height: artSize)
        if artworkFade < 1 { drawArtwork(previousArtwork, in: artRect, foreground: foreground, opacity: 1) }
        drawArtwork(artwork, in: artRect, foreground: foreground, opacity: artworkFade)

        let font = font
        let textHeight = (title as NSString).size(withAttributes: [.font: font]).height
        let textY = midY - textHeight / 2
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: titleX, y: textY, width: titleWidth, height: textHeight)).addClip()
        let eased = Self.smooth(slide)
        var lines: [(text: String, offset: CGFloat, shift: CGFloat, opacity: CGFloat)] = []
        if let previousTitle {
            lines.append((previousTitle, previousOffset, -titleWidth * eased, 1 - 0.5 * eased))
            lines.append((title, offset, titleWidth * (1 - eased), 0.5 + 0.5 * eased))
        } else {
            lines.append((title, offset, 0, 1))
        }
        for line in lines {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: foreground.withAlphaComponent(line.opacity),
            ]
            let text = line.text as NSString
            let width = text.size(withAttributes: attributes).width
            let x = titleX + line.shift - line.offset
            text.draw(at: NSPoint(x: x, y: textY), withAttributes: attributes)
            if width > titleWidth { text.draw(at: NSPoint(x: x + width + Self.gap, y: textY), withAttributes: attributes) }
        }
        NSGraphicsContext.restoreGraphicsState()

        let bars = NSBezierPath()
        for (index, barHeight) in heights.enumerated() {
            bars.append(NSBezierPath(roundedRect: NSRect(x: barsX + CGFloat(index) * 3, y: midY - barHeight / 2,
                                                         width: 2, height: barHeight), xRadius: 1, yRadius: 1))
        }
        if barStart != nil || barEnd != nil || barFromStart != nil || barFromEnd != nil {
            let background = black ? NSColor.black : NSColor.controlBackgroundColor
            let start = TrayBarColors.blend(from: barFromStart, to: barStart, progress: barColorProgress,
                                            foreground: foreground, background: background)
            let end = TrayBarColors.blend(from: barFromEnd, to: barEnd, progress: barColorProgress,
                                          foreground: foreground, background: background)
            NSGraphicsContext.saveGraphicsState()
            bars.addClip()
            NSGradient(starting: start, ending: end)?
                .draw(in: NSRect(x: barsX, y: midY - height / 2, width: Self.barsWidth, height: height), angle: 0)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            foreground.setFill()
            bars.fill()
        }
    }

    private func drawArtwork(_ image: NSImage?, in rect: NSRect, foreground: NSColor, opacity: CGFloat) {
        guard opacity > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).addClip()
        context.setAlpha(opacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if let image {
            image.draw(in: rect)
        } else {
            foreground.withAlphaComponent(0.12).setFill()
            rect.fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: rect.height * 0.8), .foregroundColor: foreground,
            ]
            let note = "♫" as NSString
            let noteSize = note.size(withAttributes: attributes)
            note.draw(at: NSPoint(x: rect.midX - noteSize.width / 2, y: rect.midY - noteSize.height / 2), withAttributes: attributes)
        }
        context.endTransparencyLayer()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Bar color rules from desktop `tray_pill_darwin.m`: artwork accents are blended
/// toward the label color until they reach 3:1 contrast against the pill.
enum TrayBarColors {
    static func color(hex: String) -> NSColor? {
        guard let value = ThemeColor(hex)?.rgb else { return nil }
        return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    /// WCAG relative luminance. Call within the drawing appearance for dynamic colors.
    static func luminance(_ color: NSColor) -> CGFloat {
        guard let color = color.usingColorSpace(.deviceRGB) else { return 0 }
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The first 10% step from the accent toward the foreground that reaches 3:1
    /// contrast on the foreground's side of the background; otherwise the foreground.
    static func readable(_ accent: NSColor, foreground: NSColor, background: NSColor) -> NSColor {
        let backdrop = luminance(background)
        let lighter = luminance(foreground) > backdrop
        for step in 0...10 {
            let candidate = accent.blended(withFraction: CGFloat(step) / 10, of: foreground) ?? foreground
            let value = luminance(candidate)
            let ratio = (max(value, backdrop) + 0.05) / (min(value, backdrop) + 0.05)
            if ratio >= 3, lighter ? value > backdrop : value < backdrop { return candidate }
        }
        return foreground
    }

    static func blend(from: NSColor?, to: NSColor?, progress: CGFloat, foreground: NSColor, background: NSColor) -> NSColor {
        let start = readable(from ?? foreground, foreground: foreground, background: background)
        let end = readable(to ?? foreground, foreground: foreground, background: background)
        let blended = start.blended(withFraction: progress, of: end) ?? end
        // Resolve dynamic colors now so a later appearance cannot change them.
        return blended.usingColorSpace(.deviceRGB) ?? blended
    }
}
