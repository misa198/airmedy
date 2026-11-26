import MetalKit
import SwiftUI
import Synchronization
import simd

/// Four rotating cover sprites under a filter chain (stacked blurs, color matrices and two bulge
/// warps), drawn at point resolution and 30 fps on opaque black. A missing cover keeps the previous
/// one on screen.
struct BlurredArtworkBackground: NSViewRepresentable {
    /// Stops rendering once the newest cover has faded in.
    let reduceMotion: Bool
    var artwork: NSImage? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LivingArtworkBackground.ArtworkMetalView {
        LivingArtworkBackground.ArtworkMetalView(
            renderer: MTLCreateSystemDefaultDevice().flatMap(BlurredArtworkRenderer.init(device:)),
            resolution: .points, fps: 30)
    }

    func updateNSView(_ view: LivingArtworkBackground.ArtworkMetalView, context: Context) {
        guard let renderer = view.renderer as? BlurredArtworkRenderer else { return }
        renderer.setStaticMode(reduceMotion)
        context.coordinator.updateArtwork(artwork, renderer: renderer) { [weak view] in view?.wake() }
        view.wake()
    }

    static func dismantleNSView(_ view: LivingArtworkBackground.ArtworkMetalView, coordinator: Coordinator) {
        view.stop()
        coordinator.cancel()
        (view.renderer as? BlurredArtworkRenderer)?.removeAll()
    }

    /// Owns cover loading; the latest image always wins.
    final class Coordinator {
        private var artwork: NSImage?
        private var task: Task<Void, Never>?

        func cancel() {
            task?.cancel()
            task = nil
            artwork = nil
        }

        func updateArtwork(_ image: NSImage?, renderer: BlurredArtworkRenderer, prepared: @escaping () -> Void) {
            // An empty source keeps the current cover.
            guard let image, artwork !== image,
                  let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            task?.cancel()
            artwork = image
            let device = renderer.device
            task = Task { [weak self, weak renderer] in
                let texture = await Self.makeAlbumTexture(source, device: device)
                guard !Task.isCancelled, let self, self.artwork === image, let renderer, let texture else { return }
                self.task = nil
                renderer.push(texture)
                prepared()
            }
        }

        /// The cover as a mipmapped premultiplied RGBA texture, bounded to 1024 px.
        @concurrent static func makeAlbumTexture(_ image: CGImage, device: MTLDevice) async -> sending MTLTexture? {
            let scale = min(1, 1024 / Double(max(image.width, image.height, 1)))
            let width = max(1, Int((Double(image.width) * scale).rounded()))
            let height = max(1, Int((Double(image.height) * scale).rounded()))
            guard !Task.isCancelled,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = bitmap.data else { return nil }
            bitmap.interpolationQuality = .high
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard !Task.isCancelled else { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: true)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor),
                  let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer(),
                  let blit = command.makeBlitCommandEncoder() else { return nil }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: data, bytesPerRow: width * 4)
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            command.commit()
            await command.completed()
            return command.status == .completed ? texture : nil
        }
    }
}

/// Frame loop on the shared render thread.
nonisolated final class BlurredArtworkRenderer: NSObject, ArtworkFrameRenderer {
    struct Sprite: Sendable, Equatable {
        var center = SIMD2<Double>.zero
        var size = 0.0
        var rotation: Double
    }

    /// The four sprites of one cover.
    struct Container {
        let texture: MTLTexture
        var alpha = 0.0
        var time = 0.0
        var sprites: [Sprite]

        init(texture: MTLTexture, rotations: [Double]) {
            self.texture = texture
            sprites = rotations.map { Sprite(rotation: $0) }
        }
    }

    /// Stage contents and per-tick motion, separated from GPU work.
    struct Scene {
        var current: Container?
        /// Fading-out containers, in draw order.
        var last: [Container] = []

        mutating func push(_ container: Container) {
            if let current { last.append(current) }
            current = container
        }

        /// Advances by `delta` (frames at 60 fps); returns true when rendering can stop.
        mutating func tick(delta: Double, width: Double, height: Double, staticMode: Bool) -> Bool {
            for index in last.indices.reversed() {
                last[index].alpha = max(0, last[index].alpha - delta / 60)
                if last[index].alpha <= 0 { last.remove(at: index) }
            }
            guard var container = current else { return false }
            container.alpha = min(1, container.alpha + delta / 60)
            let maxSize = max(width, height)
            container.sprites[0].center = SIMD2(width / 2, height / 2)
            container.sprites[1].center = SIMD2(width / 2.5, height / 2.5)
            container.sprites[0].size = maxSize * 2.0.squareRoot()
            container.sprites[1].size = maxSize * 0.8
            container.sprites[2].size = maxSize * 0.5
            container.sprites[3].size = maxSize * 0.25
            container.time += delta
            container.sprites[0].rotation += delta / 1000
            container.sprites[1].rotation -= delta / 500
            container.sprites[2].rotation += delta / 1000
            container.sprites[3].rotation -= delta / 750
            let orbit = cos(container.time / 1000 * 0.75)
            container.sprites[2].center = SIMD2(width / 2 + width / 4 * orbit, height / 2 + width / 4 * orbit)
            let wobble = cos(container.time * 0.006 * 0.75)
            container.sprites[3].center = SIMD2(width / 2 + width / 4 * 0.1 + wobble,
                                                height / 2 + width / 4 * 0.1 + wobble)
            current = container
            return container.alpha >= 1 && last.isEmpty && staticMode
        }

        var drawOrder: [Container] { last + (current.map { [$0] } ?? []) }
    }

    /// The filter chain for a drawable size.
    struct Filters: Sendable, Equatable {
        var width: Int
        var height: Int
        /// Blur filters before the color matrices, as (strength, quality).
        var blurs: [SIMD2<Double>]
        var bulgeCenters: [SIMD2<Float>]
        var bulgeRadius: Float

        /// Variance of one five-tap pass with unit tap spacing.
        static let tapVariance = 2 * (0.153388 * 4 + 0.221461)

        /// One dense Gaussian with the variance of the whole stacked chain, in drawable pixels.
        /// Stacking sparse five-tap kernels leaves periodic ripples that streak as the sprites move.
        var sigma: Double {
            (Self.tapVariance * blurs.reduce(0) { $0 + $1.x * $1.x / $1.y }).squareRoot()
        }

        /// The blur after the color matrices, in drawable pixels.
        static let finalSigma = (tapVariance * 25).squareRoot()

        /// Power-of-two reduction that keeps the downsampled sigma at or below 16 texels.
        var downsample: Int {
            var factor = 1
            while factor < 16, sigma / Double(factor * 2) >= 8 { factor *= 2 }
            return factor
        }

        /// Size of the downsampled render targets.
        var targetSize: SIMD2<Int> {
            let factor = downsample
            return SIMD2(max(1, (width + factor - 1) / factor), max(1, (height + factor - 1) / factor))
        }

        init(width: Int, height: Int, flipBulges: Bool) {
            self.width = width
            self.height = height
            let minBorder = min(width, height), maxBorder = max(width, height)
            blurs = [SIMD2(5, 1), SIMD2(10, 1), SIMD2(20, 2), SIMD2(40, 2), SIMD2(80, 2)]
            if minBorder > 768 { blurs.append(SIMD2(160, 4)) }
            if minBorder > 1536 { blurs.append(SIMD2(320, 4)) }
            bulgeCenters = flipBulges ? [SIMD2(0.25, 1), SIMD2(0.75, 0)] : [SIMD2(0.75, 1), SIMD2(0.25, 0)]
            bulgeRadius = Float(maxBorder + minBorder) / 2
        }
    }

    private struct ColorMatrix {
        var r, g, b, a, offset: SIMD4<Float>
    }

    private struct ColorChain {
        var matrices: (ColorMatrix, ColorMatrix, ColorMatrix)

        /// Saturation 1.2, brightness 0.6, then contrast 1.3 with an offset of -0.15 / 255.
        static let standard = ColorChain(matrices: (
            ColorMatrix(r: SIMD4(1.8, -0.4, -0.4, 0), g: SIMD4(-0.4, 1.8, -0.4, 0), b: SIMD4(-0.4, -0.4, 1.8, 0),
                        a: SIMD4(0, 0, 0, 1), offset: .zero),
            ColorMatrix(r: SIMD4(0.6, 0, 0, 0), g: SIMD4(0, 0.6, 0, 0), b: SIMD4(0, 0, 0.6, 0),
                        a: SIMD4(0, 0, 0, 1), offset: .zero),
            ColorMatrix(r: SIMD4(1.3, 0, 0, 0), g: SIMD4(0, 1.3, 0, 0), b: SIMD4(0, 0, 1.3, 0),
                        a: SIMD4(0, 0, 0, 1), offset: SIMD4(repeating: Float(-0.15 / 255)) * SIMD4(1, 1, 1, 0))))
    }

    private struct SpriteUniforms {
        var center: SIMD2<Float>
        var size: SIMD2<Float>
        var screen: SIMD2<Float>
        var rotation: Float
        var alpha: Float
    }

    private struct GaussianUniforms {
        var direction: SIMD2<Float>
        var sigma: Float
        var radius: Int32
    }

    private struct OutputUniforms {
        var firstCenter: SIMD2<Float>
        var secondCenter: SIMD2<Float>
        var screen: SIMD2<Float>
        var radius: Float
        var strength: Float
    }

    /// Half-float intermediates keep gradients from quantizing into bands before the final dither.
    static let intermediateFormat = MTLPixelFormat.rgba16Float
    static let stageSampleCount = 4

    /// Downsampled render targets: a multisampled stage and two ping-pong textures.
    private struct Targets {
        var size: SIMD2<Int>
        var multisample: MTLTexture
        var textures: [MTLTexture]
    }

    private struct State {
        var scene = Scene()
        var staticMode = false
        var displayed = false
        var lastTimestamp: CFTimeInterval?
        var filters: Filters?
        var targets: Targets?
        /// Chosen once, so resizing never swaps the warp layout mid-drag.
        let flipBulges = Bool.random()
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let spritePipeline: MTLRenderPipelineState
    private let gaussianPipeline: MTLRenderPipelineState
    private let colorPipeline: MTLRenderPipelineState
    private let outputPipeline: MTLRenderPipelineState
    private let state = Mutex(State())

    init?(device: MTLDevice) {
        guard let library = device.makeDefaultLibrary(), let queue = device.makeCommandQueue() else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, blend: Bool,
                      format: MTLPixelFormat = BlurredArtworkRenderer.intermediateFormat,
                      samples: Int = 1) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.rasterSampleCount = samples
            guard let vertexFunction = library.makeFunction(name: vertex),
                  let fragmentFunction = library.makeFunction(name: fragment) else { return nil }
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = format
            if blend {
                // Normal blending on premultiplied colors.
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let sprite = pipeline("blurredArtworkSpriteVertex", "blurredArtworkSpriteFragment", blend: true,
                                    samples: Self.stageSampleCount),
              let gaussian = pipeline("blurredArtworkFullscreenVertex", "blurredArtworkGaussianFragment", blend: false),
              let color = pipeline("blurredArtworkFullscreenVertex", "blurredArtworkColorFragment", blend: false),
              let output = pipeline("blurredArtworkFullscreenVertex", "blurredArtworkOutputFragment", blend: true,
                                    format: .bgra8Unorm) else { return nil }
        self.device = device
        self.queue = queue
        spritePipeline = sprite
        gaussianPipeline = gaussian
        colorPipeline = color
        outputPipeline = output
    }

    func setStaticMode(_ enabled: Bool) {
        state.withLock { $0.staticMode = enabled }
    }

    func setDisplayed(_ displayed: Bool) {
        state.withLock { state in
            if !displayed { state.lastTimestamp = nil }
            state.displayed = displayed
        }
    }

    /// A new container with random sprite rotations fades in over the current one.
    func push(_ texture: MTLTexture) {
        let rotations = (0..<4).map { _ in Double.random(in: 0..<1) * .pi * 2 }
        state.withLock { $0.scene.push(Container(texture: texture, rotations: rotations)) }
    }

    func removeAll() {
        state.withLock { state in
            state.scene = Scene()
            state.targets = nil
        }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let drawable = update.drawable
        let width = drawable.texture.width, height = drawable.texture.height
        let frame: Frame? =
            state.withLock { state in
                guard state.displayed else { return nil }
                let timestamp = update.targetPresentationTimestamp
                // Elapsed milliseconds (capped at 100) as 60-fps frames.
                let elapsed = min(max(0, (timestamp - (state.lastTimestamp ?? timestamp)) * 1000), 100)
                state.lastTimestamp = timestamp
                let stop = state.scene.tick(delta: elapsed * 0.06, width: Double(width), height: Double(height),
                                            staticMode: state.staticMode)
                if stop { state.lastTimestamp = nil }
                if state.filters?.width != width || state.filters?.height != height {
                    state.filters = Filters(width: width, height: height, flipBulges: state.flipBulges)
                }
                guard let filters = state.filters else { return nil }
                // Live resizing changes the drawable every frame; reallocate only when the downsampled size changes.
                if state.targets?.size != filters.targetSize { state.targets = makeTargets(filters) }
                guard let targets = state.targets else { return nil }
                // Nothing changes on an empty stage, so idle after clearing it.
                return Frame(containers: state.scene.drawOrder, filters: filters, targets: targets,
                             stop: stop || state.scene.current == nil)
            }
        guard let frame else {
            link.isPaused = true
            return
        }
        guard let command = queue.makeCommandBuffer() else { return }
        func pass(_ texture: MTLTexture, load: MTLLoadAction, clear: MTLClearColor = MTLClearColorMake(0, 0, 0, 0))
            -> MTLRenderCommandEncoder? {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = texture
            descriptor.colorAttachments[0].loadAction = load
            descriptor.colorAttachments[0].clearColor = clear
            descriptor.colorAttachments[0].storeAction = .store
            return command.makeRenderCommandEncoder(descriptor: descriptor)
        }
        let black = MTLClearColorMake(0, 0, 0, 1)
        if frame.containers.isEmpty {
            // An empty stage filters to nothing over the black background.
            pass(drawable.texture, load: .clear, clear: black)?.endEncoding()
        } else {
            encodeStage(frame, command: command, drawable: drawable.texture, pass: pass)
        }
        command.present(drawable)
        command.commit()
        if frame.stop { link.isPaused = true }
    }

    private struct Frame {
        var containers: [Container]
        var filters: Filters
        var targets: Targets
        var stop: Bool
    }

    private func makeTargets(_ filters: Filters) -> Targets? {
        let size = filters.targetSize
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.intermediateFormat, width: size.x, height: size.y, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let textures = (0..<2).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        descriptor.textureType = .type2DMultisample
        descriptor.sampleCount = Self.stageSampleCount
        descriptor.usage = .renderTarget
        descriptor.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
        guard textures.count == 2, let multisample = device.makeTexture(descriptor: descriptor) else { return nil }
        return Targets(size: size, multisample: multisample, textures: textures)
    }

    private func encodeStage(_ frame: Frame, command: MTLCommandBuffer, drawable: MTLTexture,
                             pass: (MTLTexture, MTLLoadAction, MTLClearColor) -> MTLRenderCommandEncoder?) {
        let filters = frame.filters
        let screen = SIMD2<Float>(Float(filters.width), Float(filters.height))
        var source = frame.targets.textures[0], destination = frame.targets.textures[1]
        let stagePass = MTLRenderPassDescriptor()
        stagePass.colorAttachments[0].texture = frame.targets.multisample
        stagePass.colorAttachments[0].resolveTexture = source
        stagePass.colorAttachments[0].loadAction = .clear
        stagePass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        stagePass.colorAttachments[0].storeAction = .multisampleResolve
        guard let stage = command.makeRenderCommandEncoder(descriptor: stagePass) else { return }
        stage.setRenderPipelineState(spritePipeline)
        for container in frame.containers {
            stage.setFragmentTexture(container.texture, index: 0)
            for sprite in container.sprites {
                var uniforms = SpriteUniforms(center: SIMD2(Float(sprite.center.x), Float(sprite.center.y)),
                                              size: SIMD2(repeating: Float(sprite.size)), screen: screen,
                                              rotation: Float(sprite.rotation), alpha: Float(container.alpha))
                stage.setVertexBytes(&uniforms, length: MemoryLayout<SpriteUniforms>.stride, index: 0)
                stage.setFragmentBytes(&uniforms, length: MemoryLayout<SpriteUniforms>.stride, index: 0)
                stage.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        stage.endEncoding()

        func filterPass(_ pipeline: MTLRenderPipelineState, bytes: UnsafeRawPointer, length: Int) {
            guard let encoder = pass(destination, .dontCare, MTLClearColorMake(0, 0, 0, 0)) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(bytes, length: length, index: 0)
            encoder.setFragmentTexture(source, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            swap(&source, &destination)
        }
        func gaussian(sigma: Double) {
            let texelSigma = sigma / Double(filters.downsample)
            let radius = Int32(min(96, (texelSigma * 3).rounded(.up)))
            for direction in [SIMD2<Float>(1 / Float(source.width), 0), SIMD2<Float>(0, 1 / Float(source.height))] {
                var uniforms = GaussianUniforms(direction: direction, sigma: Float(texelSigma),
                                                radius: texelSigma < 0.25 ? 0 : radius)
                filterPass(gaussianPipeline, bytes: &uniforms, length: MemoryLayout<GaussianUniforms>.stride)
            }
        }
        gaussian(sigma: filters.sigma)
        var chain = ColorChain.standard
        filterPass(colorPipeline, bytes: &chain, length: MemoryLayout<ColorChain>.stride)
        gaussian(sigma: Filters.finalSigma)
        // The output blends onto opaque black.
        guard let output = pass(drawable, .clear, MTLClearColorMake(0, 0, 0, 1)) else { return }
        var uniforms = OutputUniforms(firstCenter: filters.bulgeCenters[0], secondCenter: filters.bulgeCenters[1],
                                      screen: screen, radius: filters.bulgeRadius, strength: 1)
        output.setRenderPipelineState(outputPipeline)
        output.setFragmentBytes(&uniforms, length: MemoryLayout<OutputUniforms>.stride, index: 0)
        output.setFragmentTexture(source, index: 0)
        output.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        output.endEncoding()
    }
}
