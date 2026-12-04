import Metal
import UIKit

/// Hosts a Metal artwork renderer while the fullscreen scene is active.
final class IOSArtworkMetalView: UIView {
    enum Resolution {
        case backing(scale: CGFloat)
        case points
    }

    override class var layerClass: AnyClass { CAMetalLayer.self }

    let renderer: (any ArtworkFrameRenderer)?
    private let resolution: Resolution
    private var renderThread: LivingArtworkRenderThread?
    private var sceneActive = false
    private var displayed = false

    init(renderer: (any ArtworkFrameRenderer)?, resolution: Resolution = .backing(scale: 0.75), fps: Float = 60) {
        self.renderer = renderer
        self.resolution = resolution
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        guard let renderer, let layer = layer as? CAMetalLayer else { return }
        layer.device = renderer.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.drawableSize = CGSize(width: 1, height: 1)
        let link = CAMetalDisplayLink(metalLayer: layer)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, fps), maximum: fps, preferred: fps)
        link.delegate = renderer
        link.isPaused = true
        renderThread = LivingArtworkRenderThread(link: link)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawable()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDrawable()
    }

    func setSceneActive(_ active: Bool) {
        guard sceneActive != active else { return }
        sceneActive = active
        updateDrawable()
    }

    func wake() {
        if displayed { renderThread?.setPaused(false) }
    }

    func stop() {
        displayed = false
        renderer?.setDisplayed(false)
        renderThread?.stop()
        renderThread = nil
    }

    private func updateDrawable() {
        guard let renderThread, let layer = layer as? CAMetalLayer else { return }
        let visible = sceneActive && window != nil && bounds.width > 0 && bounds.height > 0
        if displayed != visible {
            displayed = visible
            renderer?.setDisplayed(visible)
            renderThread.setPaused(!visible)
        }
        guard visible else { return }
        let scale: CGFloat = switch resolution {
        case .backing(let scale): contentScaleFactor * scale
        case .points: 1
        }
        let size = CGSize(width: max(1, (bounds.width * scale).rounded(.up)),
                          height: max(1, (bounds.height * scale).rounded(.up)))
        if layer.drawableSize != size {
            layer.drawableSize = size
            wake()
        }
    }
}
