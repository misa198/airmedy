import MetalKit
import SwiftUI
import Synchronization
import simd

/// The Living artwork renderer chosen in settings.
struct LivingArtworkStyleBackground: View {
    let style: LivingArtworkStyle
    let reduceMotion: Bool
    var artwork: NSImage?

    var body: some View {
        switch style {
        case .mesh: LivingArtworkBackground(reduceMotion: reduceMotion, artwork: artwork)
        case .blurred: BlurredArtworkBackground(reduceMotion: reduceMotion, artwork: artwork)
        }
    }
}

/// Cover-driven mesh gradient. Without a cover the view stays transparent, so the view underneath
/// shows through.
struct LivingArtworkBackground: NSViewRepresentable {
    /// Renders frames only until a cover fade settles.
    let reduceMotion: Bool
    var artwork: NSImage? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ArtworkMetalView {
        ArtworkMetalView(renderer: MTLCreateSystemDefaultDevice().flatMap(LivingArtworkRenderer.init(device:)))
    }

    func updateNSView(_ view: ArtworkMetalView, context: Context) {
        guard let renderer = view.renderer as? LivingArtworkRenderer else { return }
        renderer.setStaticMode(reduceMotion)
        context.coordinator.updateArtwork(artwork, renderer: renderer) { [weak view] in view?.wake() }
        view.wake()
    }

    static func dismantleNSView(_ view: ArtworkMetalView, coordinator: Coordinator) {
        view.stop()
        coordinator.cancel()
        (view.renderer as? LivingArtworkRenderer)?.removeAll()
    }

    /// Owns cover preparation; the latest image always wins.
    final class Coordinator {
        private var artwork: NSImage?
        private var task: Task<Void, Never>?

        func cancel() {
            task?.cancel()
            task = nil
            artwork = nil
        }

        func updateArtwork(_ image: NSImage?, renderer: LivingArtworkRenderer, prepared: @escaping () -> Void) {
            guard artwork !== image else { return }
            task?.cancel()
            task = nil
            artwork = image
            guard let image else {
                renderer.setNoCover()
                prepared()
                return
            }
            // A cover that cannot be read keeps the previous one.
            guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let device = renderer.device
            task = Task { [weak self, weak renderer] in
                let layer = await Self.makeLayer(source, device: device)
                guard !Task.isCancelled, let self, self.artwork === image, let renderer, let layer else { return }
                self.task = nil
                renderer.push(layer)
                prepared()
            }
        }

        /// A 32×32 filtered cover and a randomly chosen mesh layout.
        @concurrent static func makeLayer(_ image: CGImage, device: MTLDevice) async -> sending LivingArtworkRenderer.Layer? {
            guard let texture = await makeArtworkTexture(image, device: device), !Task.isCancelled else { return nil }
            let geometry = LivingArtworkMesh.geometry(for: LivingArtworkMesh.chooseControlPoints())
            guard !Task.isCancelled,
                  let vertices = device.makeBuffer(bytes: geometry.vertices,
                                                   length: geometry.vertices.count * MemoryLayout<SIMD4<Float>>.stride),
                  let indices = device.makeBuffer(bytes: geometry.indices,
                                                  length: geometry.indices.count * MemoryLayout<UInt32>.stride)
            else { return nil }
            return LivingArtworkRenderer.Layer(vertices: vertices, indices: indices,
                                               indexCount: geometry.indices.count, texture: texture)
        }

        @concurrent static func makeArtworkTexture(_ image: CGImage, device: MTLDevice) async -> sending MTLTexture? {
            let size = 32
            guard !Task.isCancelled,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                         bytesPerRow: size * 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = bitmap.data else { return nil }
            bitmap.interpolationQuality = .low
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            var pixels = [UInt8](UnsafeBufferPointer(start: bytes, count: size * size * 4))
            // The filter works on unpremultiplied RGBA.
            for offset in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Int(pixels[offset + 3])
                guard alpha > 0, alpha < 255 else { continue }
                for channel in 0..<3 {
                    pixels[offset + channel] = UInt8(min(255, (Int(pixels[offset + channel]) * 255 + alpha / 2) / alpha))
                }
            }
            LivingArtworkImage.filter(&pixels, width: size, height: size)
            guard !Task.isCancelled else { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                            withBytes: pixels, bytesPerRow: size * 4)
            return texture
        }
    }

    /// Hosts a CAMetalLayer whose frames are produced on a dedicated render thread, so main-thread
    /// work such as track changes, cover decoding or lyrics layout cannot stall the motion.
    final class ArtworkMetalView: NSView {
        /// How the drawable size relates to the view size.
        enum Resolution {
            /// View size × backing scale × scale.
            case backing(scale: CGFloat)
            /// View size in points.
            case points
        }

        let renderer: (any ArtworkFrameRenderer)?
        private let resolution: Resolution
        private var renderThread: LivingArtworkRenderThread?

        /// Defaults suit the mesh renderer: 0.75 render scale and 60 fps.
        init(renderer: (any ArtworkFrameRenderer)?, resolution: Resolution = .backing(scale: 0.75), fps: Float = 60) {
            self.renderer = renderer
            self.resolution = resolution
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            guard let renderer, let layer = layer as? CAMetalLayer else { return }
            let link = CAMetalDisplayLink(metalLayer: layer)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, fps), maximum: fps, preferred: fps)
            link.delegate = renderer
            link.isPaused = true
            renderThread = LivingArtworkRenderThread(link: link)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func makeBackingLayer() -> CALayer {
            let layer = CAMetalLayer()
            layer.device = renderer?.device
            layer.pixelFormat = .bgra8Unorm
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.framebufferOnly = true
            layer.isOpaque = false
            layer.drawableSize = CGSize(width: 1, height: 1)
            layer.presentsWithTransaction = false
            return layer
        }

        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {}

        static func drawableSize(for size: CGSize, scale: CGFloat) -> CGSize {
            CGSize(width: max(1, (size.width * scale).rounded(.up)),
                   height: max(1, (size.height * scale).rounded(.up)))
        }

        private func updateDrawableSize() {
            guard let layer = layer as? CAMetalLayer else { return }
            let scale: CGFloat = switch resolution {
            case .backing(let renderScale): (window?.backingScaleFactor ?? 2) * renderScale
            case .points: 1
            }
            let size = Self.drawableSize(for: bounds.size, scale: scale)
            if layer.drawableSize != size { layer.drawableSize = size }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            updateDrawableSize()
            refreshVisibility()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            updateDrawableSize()
            wake()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(refreshVisibility),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            updateDrawableSize()
            refreshVisibility()
        }

        private var isDisplayed: Bool {
            window?.isVisible == true && window?.occlusionState.contains(.visible) == true
                && bounds.width > 0 && bounds.height > 0
        }

        @objc func refreshVisibility() {
            let visible = isDisplayed
            renderer?.setDisplayed(visible)
            renderThread?.setPaused(!visible)
        }

        /// Requests frames; the renderer idles the link again once nothing changes.
        func wake() {
            if isDisplayed { renderThread?.setPaused(false) }
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            renderThread?.stop()
            renderThread = nil
        }
    }
}

/// Cover pixel treatment on unpremultiplied RGBA bytes.
nonisolated enum LivingArtworkImage {
    static func filter(_ pixels: inout [UInt8], width: Int, height: Int) {
        adjustColors(&pixels, count: width * height)
        blur(&pixels, width: width, height: height, radius: 2, quality: 4)
    }

    /// Contrast 0.4, saturation 3, contrast 1.7, brightness 0.75; alpha is untouched.
    static func adjustColors(_ pixels: inout [UInt8], count: Int) {
        // Results round half to even and clamp to 0...255.
        func store(_ value: Double) -> UInt8 {
            UInt8(min(max(value, 0), 255).rounded(.toNearestOrEven))
        }
        for offset in stride(from: 0, to: count * 4, by: 4) {
            var r = Double(pixels[offset]), g = Double(pixels[offset + 1]), b = Double(pixels[offset + 2])
            r = (r - 128) * 0.4 + 128
            g = (g - 128) * 0.4 + 128
            b = (b - 128) * 0.4 + 128
            let gray = r * 0.3 + g * 0.59 + b * 0.11
            r = gray * -2 + r * 3
            g = gray * -2 + g * 3
            b = gray * -2 + b * 3
            r = (r - 128) * 1.7 + 128
            g = (g - 128) * 1.7 + 128
            b = (b - 128) * 1.7 + 128
            pixels[offset] = store(r * 0.75)
            pixels[offset + 1] = store(g * 0.75)
            pixels[offset + 2] = store(b * 0.75)
        }
    }

    /// Repeated edge-clamped box blur over all four channels.
    static func blur(_ pixels: inout [UInt8], width: Int, height: Int, radius: Int, quality: Int) {
        let wm = width - 1, hm = height - 1
        let rad1 = radius + 1
        let div2 = 1 / Double((radius + rad1) * (radius + rad1))
        var sums = [SIMD4<Int>](repeating: .zero, count: width * height)
        func pixel(_ offset: Int) -> SIMD4<Int> {
            SIMD4(Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]), Int(pixels[offset + 3]))
        }
        for _ in 0..<quality {
            for y in 0..<height {
                let row = y * width * 4
                var sum = pixel(row) &* rad1
                for i in 1...max(radius, 1) where i <= radius { sum &+= pixel(row + (min(i, wm) << 2)) }
                for x in 0..<width {
                    sums[y * width + x] = sum
                    sum &+= pixel(row + (min(x + rad1, wm) << 2)) &- pixel(row + (max(x - radius, 0) << 2))
                }
            }
            for x in 0..<width {
                var index = x
                var sum = sums[index] &* rad1
                for i in 1...max(radius, 1) where i <= radius {
                    index += i > hm ? 0 : width
                    sum &+= sums[index]
                }
                for y in 0..<height {
                    let offset = (y * width + x) * 4
                    for channel in 0..<4 {
                        pixels[offset + channel] = UInt8(clamping: Int(Double(sum[channel]) * div2 + 0.5))
                    }
                    sum &+= sums[x + min(y + rad1, hm) * width] &- sums[x + max(y - radius, 0) * width]
                }
            }
        }
    }
}

/// A display-link frame producer hosted by `LivingArtworkBackground.ArtworkMetalView`.
nonisolated protocol ArtworkFrameRenderer: CAMetalDisplayLinkDelegate {
    var device: MTLDevice { get }
    /// Called on the main thread when window visibility changes.
    func setDisplayed(_ displayed: Bool)
}

/// Runs a display link on its own run loop thread. Pause and stop requests are delivered to that thread.
nonisolated final class LivingArtworkRenderThread: NSObject {
    private let link: CAMetalDisplayLink
    private var thread: Thread?

    init(link: CAMetalDisplayLink) {
        self.link = link
        super.init()
        let thread = Thread(target: self, selector: #selector(run), object: nil)
        thread.name = "Airmedy.LivingArtwork"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    /// Called on the main thread.
    func setPaused(_ paused: Bool) {
        guard let thread else { return }
        perform(#selector(applyPaused(_:)), on: thread, with: NSNumber(value: paused), waitUntilDone: false)
    }

    /// Called on the main thread; the thread invalidates the link and exits.
    func stop() {
        guard let thread else { return }
        self.thread = nil
        perform(#selector(finish), on: thread, with: nil, waitUntilDone: false)
    }

    @objc private func run() {
        let runLoop = RunLoop.current
        link.add(to: runLoop, forMode: .default)
        while !Thread.current.isCancelled {
            _ = runLoop.run(mode: .default, before: .distantFuture)
        }
    }

    @objc private func applyPaused(_ paused: NSNumber) {
        link.isPaused = paused.boolValue
    }

    @objc private func finish() {
        link.invalidate()
        Thread.current.cancel()
    }
}

/// Mesh gradient frame loop. Inputs arrive from the main thread under a lock; frames are
/// encoded on the render thread from a snapshot of that state.
nonisolated final class LivingArtworkRenderer: NSObject, ArtworkFrameRenderer {
    /// A cover texture, its mesh, and its fade alpha in -0.1...1.1.
    struct Layer {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int
        let texture: MTLTexture
        var alpha: Double = 0
    }

    /// Fade bookkeeping, separated from GPU work.
    struct Fades {
        var layers: [Layer] = []
        var isNoCover = true

        /// Advances fades by `delta` milliseconds; returns true once nothing is fading.
        mutating func advance(delta: Double) -> Bool {
            guard let latest = layers.indices.last else { return false }
            let deltaFactor = delta / 500
            if isNoCover {
                var hasActiveStates = false
                for index in layers.indices.reversed() {
                    if layers[index].alpha <= -0.1 {
                        layers.remove(at: index)
                    } else {
                        layers[index].alpha = max(-0.1, layers[index].alpha - deltaFactor)
                        hasActiveStates = true
                    }
                }
                return !hasActiveStates
            }
            if layers[latest].alpha >= 1.1 {
                layers.removeFirst(layers.count - 1)
            } else {
                layers[latest].alpha = min(1.1, layers[latest].alpha + deltaFactor)
            }
            return layers.count == 1 && layers[0].alpha >= 1.1
        }
    }

    static func easeInOutSine(_ x: Double) -> Double { -(cos(.pi * x) - 1) / 2 }

    private struct State {
        var fades = Fades()
        var staticMode = false
        var displayed = false
        var lastTimestamp: CFTimeInterval?
        /// Accumulated milliseconds.
        var frameTime: Double = 0
        var target: MTLTexture?
        var multisample: MTLTexture?
    }

    private struct MeshUniforms {
        var sinAngle: Float
        var cosAngle: Float
        var targetHeight: Float
    }

    /// The mesh folds over itself; MSAA keeps those fold edges smooth before the drawable is upscaled.
    static let meshSampleCount = 4

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let meshPipeline: MTLRenderPipelineState
    private let quadPipeline: MTLRenderPipelineState
    private let state = Mutex(State())

    /// Fails when Metal is unavailable; the view underneath then remains visible.
    init?(device: MTLDevice) {
        guard let library = device.makeDefaultLibrary(), let queue = device.makeCommandQueue() else { return nil }
        let mesh = MTLRenderPipelineDescriptor()
        mesh.vertexFunction = library.makeFunction(name: "livingArtworkMeshVertex")
        mesh.fragmentFunction = library.makeFunction(name: "livingArtworkMeshFragment")
        mesh.colorAttachments[0].pixelFormat = .bgra8Unorm
        mesh.rasterSampleCount = Self.meshSampleCount
        let quad = MTLRenderPipelineDescriptor()
        quad.vertexFunction = library.makeFunction(name: "livingArtworkQuadVertex")
        quad.fragmentFunction = library.makeFunction(name: "livingArtworkQuadFragment")
        let attachment = quad.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard mesh.vertexFunction != nil, mesh.fragmentFunction != nil,
              quad.vertexFunction != nil, quad.fragmentFunction != nil,
              let meshPipeline = try? device.makeRenderPipelineState(descriptor: mesh),
              let quadPipeline = try? device.makeRenderPipelineState(descriptor: quad) else { return nil }
        self.device = device
        self.queue = queue
        self.meshPipeline = meshPipeline
        self.quadPipeline = quadPipeline
    }

    func setStaticMode(_ enabled: Bool) {
        state.withLock { state in
            guard state.staticMode != enabled else { return }
            state.staticMode = enabled
            state.lastTimestamp = nil
        }
    }

    func setDisplayed(_ displayed: Bool) {
        state.withLock { state in
            // Resume motion from the next frame instead of jumping over the hidden interval.
            if !displayed { state.lastTimestamp = nil }
            state.displayed = displayed
        }
    }

    /// A prepared cover fades in over the existing ones.
    func push(_ layer: Layer) {
        state.withLock { state in
            state.fades.layers.append(layer)
            state.fades.isNoCover = false
        }
    }

    /// An empty album fades every cover out.
    func setNoCover() {
        state.withLock { $0.fades.isNoCover = true }
    }

    func removeAll() {
        state.withLock { state in
            state.fades = Fades()
            state.target = nil
            state.multisample = nil
        }
    }

    var layerCount: Int { state.withLock { $0.fades.layers.count } }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let drawable = update.drawable
        let width = drawable.texture.width, height = drawable.texture.height
        let frame: (layers: [Layer], frameTime: Double, target: MTLTexture?, multisample: MTLTexture?, idle: Bool)? =
            state.withLock { state in
            guard state.displayed else { return nil }
            let timestamp = update.targetPresentationTimestamp
            let delta = max(0, (timestamp - (state.lastTimestamp ?? timestamp)) * 1000)
            state.lastTimestamp = timestamp
            state.frameTime += delta
            let canBeStatic = state.fades.advance(delta: delta)
            let idle = state.fades.layers.isEmpty || (canBeStatic && state.staticMode)
            // Resume with a zero delta after idling.
            if idle { state.lastTimestamp = nil }
            if !state.fades.layers.isEmpty, state.target?.width != width || state.target?.height != height {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
                descriptor.usage = [.renderTarget, .shaderRead]
                descriptor.storageMode = .private
                state.target = device.makeTexture(descriptor: descriptor)
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = Self.meshSampleCount
                descriptor.usage = .renderTarget
                descriptor.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
                state.multisample = device.makeTexture(descriptor: descriptor)
            }
            return (state.fades.layers, state.frameTime, state.target, state.multisample, idle)
        }
        guard let frame else {
            link.isPaused = true
            return
        }
        guard let command = queue.makeCommandBuffer() else { return }
        let angle = frame.frameTime / 1e4 * 2
        var uniforms = MeshUniforms(sinAngle: Float(sin(angle)), cosAngle: Float(cos(angle)),
                                    targetHeight: Float(height))
        var aspect = Float(width) / Float(height)
        func screenPass(clear: Bool) -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = clear ? .clear : .load
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .store
            return pass
        }
        if frame.layers.isEmpty || frame.target == nil || frame.multisample == nil {
            command.makeRenderCommandEncoder(descriptor: screenPass(clear: true))?.endEncoding()
        } else if let target = frame.target, let multisample = frame.multisample {
            for (index, layer) in frame.layers.enumerated() {
                let meshPass = MTLRenderPassDescriptor()
                meshPass.colorAttachments[0].texture = multisample
                meshPass.colorAttachments[0].resolveTexture = target
                meshPass.colorAttachments[0].loadAction = .clear
                meshPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
                meshPass.colorAttachments[0].storeAction = .multisampleResolve
                guard let encoder = command.makeRenderCommandEncoder(descriptor: meshPass) else { return }
                encoder.setRenderPipelineState(meshPipeline)
                encoder.setVertexBuffer(layer.vertices, offset: 0, index: 0)
                encoder.setVertexBytes(&aspect, length: MemoryLayout<Float>.stride, index: 1)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MeshUniforms>.stride, index: 0)
                encoder.setFragmentTexture(layer.texture, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: layer.indexCount, indexType: .uint32,
                                              indexBuffer: layer.indices, indexBufferOffset: 0)
                encoder.endEncoding()
                guard let quad = command.makeRenderCommandEncoder(descriptor: screenPass(clear: index == 0))
                else { return }
                var alpha = Float(Self.easeInOutSine(min(max(layer.alpha, 0), 1)))
                quad.setRenderPipelineState(quadPipeline)
                quad.setFragmentBytes(&alpha, length: MemoryLayout<Float>.stride, index: 0)
                quad.setFragmentTexture(target, index: 0)
                quad.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                quad.endEncoding()
            }
        }
        command.present(drawable)
        command.commit()
        if frame.idle { link.isPaused = true }
    }
}
