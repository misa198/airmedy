import AppKit
import SwiftUI

/// Scroll timing for overflowing single-line text, matching desktop `MarqueeText.vue`:
/// 20 pt/s, a 3 s rest whenever the text start reaches the leading edge (including the
/// initial display), and a 32 pt gap before the trailing copy so each loop is seamless.
struct MarqueeMetrics: Equatable {
    static let gap: CGFloat = 32
    static let speed: Double = 20
    static let pause: Double = 3
    static let fadeWidth: CGFloat = 16

    let containerWidth: CGFloat
    let contentWidth: CGFloat
    var pause: Double = Self.pause

    /// +1 tolerates subpixel rounding, as on desktop.
    var isOverflowing: Bool { contentWidth > containerWidth + 1 }
    var distance: CGFloat { isOverflowing ? contentWidth + Self.gap : 0 }
    var duration: Double { Double(distance) / Self.speed + pause }
    /// Fraction of each loop spent resting at the leading edge.
    var pauseFraction: Double { pause / duration }
}

/// Single-line text that is as wide as its content up to the offered width and scrolls
/// when it overflows. Scrolling is a Core Animation keyframe animation run by the render
/// server, so it stays smooth (subpixel, display refresh rate) while the main actor is
/// busy. Reduce Motion disables scrolling; `fade` softens the trailing 16 pt only while
/// the text overflows.
struct MarqueeText: NSViewRepresentable {
    let text: String
    let font: NSFont
    let color: Color
    var fade = false
    /// Rest at the leading edge; the menu bar panel uses the desktop tray's 5 s.
    var pause = MarqueeMetrics.pause

    func makeNSView(context: Context) -> MarqueeLabelView { MarqueeLabelView() }

    func updateNSView(_ view: MarqueeLabelView, context: Context) {
        view.configure(
            text: text,
            font: font,
            color: NSColor(color),
            fade: fade,
            pause: pause,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarqueeLabelView, context: Context) -> CGSize? {
        let content = MarqueeLabelView.measure(text, font: font)
        let width = proposal.width.map { min($0, content.width) } ?? content.width
        return CGSize(width: max(0, width), height: content.height)
    }
}

final class MarqueeLabelView: NSView {
    private struct Signature: Equatable {
        let metrics: MarqueeMetrics
        let text: String
        let animates: Bool
    }

    static let animationKey = "airmedy.marquee"

    private let strip = MarqueeStripView()
    private let fadeMask = CAGradientLayer()
    private var fade = false
    private var pause = MarqueeMetrics.pause
    private var reduceMotion = false
    private var signature: Signature?
    /// Layer-time start of the current loop; re-adding the animation with this begin time
    /// resumes the same phase instead of jumping back to the leading edge.
    private var loopStart: CFTimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(strip)
        fadeMask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    static func measure(_ text: String, font: NSFont) -> CGSize {
        let size = (text as NSString).size(withAttributes: [.font: font])
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        return CGSize(width: ceil(size.width), height: ceil(max(size.height, lineHeight)))
    }

    func configure(text: String, font: NSFont, color: NSColor, fade: Bool, pause: Double = MarqueeMetrics.pause, reduceMotion: Bool) {
        strip.update(text: text, font: font, color: color)
        toolTip = text
        setAccessibilityLabel(text)
        self.fade = fade
        self.pause = pause
        self.reduceMotion = reduceMotion
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        signature = nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let content = Self.measure(strip.text, font: strip.font)
        let metrics = MarqueeMetrics(containerWidth: bounds.width, contentWidth: content.width, pause: pause)
        strip.showsCopy = metrics.isOverflowing
        strip.contentWidth = content.width
        let scale = window?.backingScaleFactor ?? 2
        strip.frame = CGRect(
            x: 0,
            y: ((bounds.height - content.height) / 2 * scale).rounded() / scale,
            width: content.width * 2 + MarqueeMetrics.gap,
            height: content.height
        )
        updateMask(active: fade && metrics.isOverflowing)

        let next = Signature(
            metrics: metrics,
            text: strip.text,
            animates: metrics.isOverflowing && !reduceMotion && window != nil
        )
        if next != signature {
            signature = next
            restartAnimation(next)
        } else if next.animates, strip.layer?.animation(forKey: Self.animationKey) == nil {
            // AppKit/SwiftUI may drop layer animations (e.g. when a layer is re-hosted);
            // restore the loop at its current phase.
            addAnimation(next.metrics)
        }
    }

    private func updateMask(active: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if active, bounds.width > 0 {
            fadeMask.frame = bounds
            let solid = max(0, (bounds.width - MarqueeMetrics.fadeWidth) / bounds.width)
            fadeMask.locations = [0, NSNumber(value: Double(solid)), 1]
            layer?.mask = fadeMask
        } else {
            layer?.mask = nil
        }
        CATransaction.commit()
    }

    /// Text or width changes restart the loop from its leading rest, as on desktop.
    private func restartAnimation(_ signature: Signature) {
        guard let stripLayer = strip.layer else { return }
        stripLayer.removeAnimation(forKey: Self.animationKey)
        guard signature.animates else { return }
        loopStart = stripLayer.convertTime(CACurrentMediaTime(), from: nil)
        addAnimation(signature.metrics)
    }

    private func addAnimation(_ metrics: MarqueeMetrics) {
        guard let stripLayer = strip.layer else { return }
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, 0, -metrics.distance]
        animation.keyTimes = [0, NSNumber(value: metrics.pauseFraction), 1]
        animation.calculationMode = .linear
        animation.duration = metrics.duration
        animation.beginTime = loopStart
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        // Slow scrolling needs the display's full refresh rate (ProMotion) to look smooth.
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        stripLayer.add(animation, forKey: Self.animationKey)
    }
}

/// Renders the text and, while overflowing, its trailing copy into a bitmap set as the
/// layer's contents; the layer is moved by a transform animation, so scrolling never
/// redraws text. A bitmap is used instead of `draw(_:)` because AppKit only invalidates
/// the strip's visible rect (clipped by the narrow container), which left the trailing
/// copy undrawn: the text scrolled out to blank and then snapped back.
private final class MarqueeStripView: NSView {
    private(set) var text = ""
    private(set) var font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private var color = NSColor.labelColor

    var contentWidth: CGFloat = 0 {
        didSet { if contentWidth != oldValue { needsDisplay = true } }
    }

    var showsCopy = false {
        didSet { if showsCopy != oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    func update(text: String, font: NSFont, color: NSColor) {
        // `NSColor(Color)` returns a new object on every SwiftUI update; compare resolved
        // components so periodic playback updates do not redraw the text.
        let sameColor = color == self.color || color.usingColorSpace(.sRGB) == self.color.usingColorSpace(.sRGB)
        guard text != self.text || font != self.font || !sameColor else { return }
        self.text = text
        self.font = font
        self.color = color
        needsDisplay = true
    }

    override func updateLayer() {
        guard let layer else { return }
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.contentsGravity = .left
        layer.contents = renderContents(scale: scale)
        CATransaction.commit()
    }

    private func renderContents(scale: CGFloat) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let height = MarqueeLabelView.measure(text, font: font).height
        let width = showsCopy ? contentWidth * 2 + MarqueeMetrics.gap : contentWidth
        let pixelsWide = Int(ceil(width * scale))
        let pixelsHigh = Int(ceil(height * scale))
        guard pixelsWide > 0, pixelsHigh > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: pixelsWide,
                  pixelsHigh: pixelsHigh,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              )
        else { return nil }
        // AppKit derives the drawing scale when it creates the context.
        rep.size = CGSize(width: CGFloat(pixelsWide) / scale, height: CGFloat(pixelsHigh) / scale)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let string = text as NSString
            string.draw(at: .zero, withAttributes: attributes)
            if showsCopy {
                string.draw(at: CGPoint(x: contentWidth + MarqueeMetrics.gap, y: 0), withAttributes: attributes)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
