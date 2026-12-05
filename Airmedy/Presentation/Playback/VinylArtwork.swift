import QuartzCore
import SwiftUI

struct VinylRotation {
    static let period = 12.0
    static let playingSpeed = 360 / period
    static let acceleration = playingSpeed * 1.5
    static let deceleration = playingSpeed / 1.5
    private(set) var angle = 0.0
    private(set) var speed = 0.0

    mutating func advance(seconds: Double, playing: Bool) {
        let target = playing ? Self.playingSpeed : 0
        let acceleration = playing ? Self.acceleration : -Self.deceleration
        let ramp = min(seconds, abs((target - speed) / acceleration))
        angle += speed * ramp + acceleration * ramp * ramp / 2 + target * (seconds - ramp)
        angle.formTruncatingRemainder(dividingBy: 360)
        speed = min(Self.playingSpeed, max(0, speed + acceleration * ramp))
    }
}

struct VinylArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPlaying: Bool
    let progress: Double
    let image: NSImage?
    let blend: FullscreenArtworkBlend?

    var body: some View {
        GeometryReader { geometry in
            let diameter = min(geometry.size.width, geometry.size.height)
            Circle()
                .fill(AngularGradient(colors: [.black, Color(white: 0.22), .black, Color(white: 0.18), .black],
                                      center: .center))
                .overlay {
                    ForEach(1...10, id: \.self) { ring in
                        Circle().inset(by: diameter * CGFloat(ring) * 0.0153)
                            .stroke(.white.opacity(0.09), lineWidth: 0.7)
                    }
                }
                .overlay {
                    VinylDiscLabel(image: image, isPlaying: isPlaying, reduceMotion: reduceMotion,
                                   blend: blend)
                        .equatable()
                        .frame(width: diameter * 0.66, height: diameter * 0.66)
                        .clipShape(Circle())
                }
                .frame(width: diameter, height: diameter)
                .overlay(alignment: .topTrailing) {
                    VinylArmLayer(isPlaying: isPlaying, progress: progress, reduceMotion: reduceMotion)
                        .frame(width: diameter * 0.45, height: diameter * 0.65)
                        .offset(x: diameter * 0.10)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// Only artwork and transport changes enter the spinning layer. Seek previews update the arm separately.
private struct VinylDiscLabel: NSViewRepresentable, Equatable {
    let image: NSImage?
    let isPlaying: Bool
    let reduceMotion: Bool
    let blend: FullscreenArtworkBlend?

    func makeNSView(context: Context) -> VinylDiscView { VinylDiscView() }

    func updateNSView(_ view: VinylDiscView, context: Context) {
        view.setArtwork(image, blend: blend)
        view.setTransport(isPlaying: isPlaying, reduceMotion: reduceMotion)
    }
}

final class VinylDiscView: NSView {
    private let artwork = CALayer()
    private let outgoing = CALayer()
    private lazy var placeholder: CGImage? = ImageRenderer(content:
        Color.white.opacity(0.05).overlay {
            Image(systemName: "music.note").font(.system(size: 80)).foregroundStyle(.white.opacity(0.15))
        }.frame(width: 200, height: 200)
    ).cgImage
    private var displayedBlend: FullscreenArtworkBlend?
    private var image: NSImage?
    private var playing: Bool?
    private var reduced = false
    private var rotation = VinylRotation()
    private var changedAt: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        artwork.contentsGravity = .resizeAspectFill
        artwork.masksToBounds = true
        layer?.addSublayer(artwork)
        outgoing.contentsGravity = .resizeAspectFill
        outgoing.opacity = 0
        artwork.addSublayer(outgoing)
        // Keep the placeholder in the same rotating coordinate system as the artwork.
        artwork.contents = placeholder
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        artwork.bounds = CGRect(origin: .zero, size: bounds.size)
        outgoing.frame = artwork.bounds
        artwork.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func setArtwork(_ next: NSImage?, blend: FullscreenArtworkBlend?) {
        guard next !== image || blend != displayedBlend else { return }
        displayedBlend = blend
        image = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let next {
            artwork.contents = next
        } else {
            artwork.contents = placeholder
        }
        outgoing.removeAnimation(forKey: "artworkFade")
        outgoing.contents = blend?.previous
        if let blend {
            let opacity = blend.remainingOpacity(at: .now)
            if opacity > 0 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = opacity
                fade.toValue = 0
                fade.duration = opacity * blend.duration
                fade.timingFunction = CAMediaTimingFunction(name: .linear)
                outgoing.add(fade, forKey: "artworkFade")
            }
        }
        CATransaction.commit()
    }

    func setTransport(isPlaying: Bool, reduceMotion: Bool) {
        guard playing != isPlaying || reduced != reduceMotion else { return }
        let now = artwork.convertTime(CACurrentMediaTime(), from: nil)
        if let playing, !reduced {
            rotation.advance(seconds: max(0, now - changedAt), playing: playing)
        }
        playing = isPlaying
        reduced = reduceMotion
        changedAt = now
        let target = isPlaying ? VinylRotation.playingSpeed : 0
        let ramp = abs(target - rotation.speed) / (isPlaying ? VinylRotation.acceleration : VinylRotation.deceleration)
        let start = -rotation.angle * .pi / 180
        let end = start - (rotation.speed + target) * 0.5 * ramp * .pi / 180
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        artwork.removeAnimation(forKey: "ramp")
        artwork.removeAnimation(forKey: "spin")
        if reduceMotion {
            rotation = VinylRotation()
            artwork.transform = CATransform3DIdentity
            return
        }
        artwork.transform = CATransform3DMakeRotation(end, 0, 0, 1)
        if ramp > 0 {
            let animation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            animation.values = (0...24).map { index -> Double in
                let t = Double(index) / 24
                return start - (rotation.speed + (target - rotation.speed) * t / 2) * ramp * t * .pi / 180
            }
            animation.beginTime = now
            animation.duration = ramp
            artwork.add(animation, forKey: "ramp")
        }
        if isPlaying {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = end
            spin.toValue = end - 2 * .pi
            spin.beginTime = now + ramp
            spin.duration = VinylRotation.period
            spin.repeatCount = .infinity
            artwork.add(spin, forKey: "spin")
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct VinylArmLayer: NSViewRepresentable {
    let isPlaying: Bool
    let progress: Double
    let reduceMotion: Bool

    func makeNSView(context: Context) -> VinylArmView { VinylArmView() }

    func updateNSView(_ view: VinylArmView, context: Context) {
        view.move(to: isPlaying ? 2 + 20 * progress : -9, playing: isPlaying, reduced: reduceMotion)
    }
}

final class VinylArmView: NSView {
    private let arm = CALayer()
    private var target: Double?
    private var playing: Bool?
    private var reduced = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arm.anchorPoint = CGPoint(x: 0.5, y: 0.8)
        let renderer = ImageRenderer(content: VinylTonearm().frame(width: 160, height: 550))
        renderer.scale = 2
        arm.contents = renderer.cgImage
        layer?.addSublayer(arm)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Reserve the full sweep inside the native view, including the parked headshell.
        let diameter = bounds.height / 0.65
        arm.bounds = CGRect(x: 0, y: 0, width: diameter * 0.16, height: diameter * 0.55)
        arm.position = CGPoint(x: diameter * 0.31, y: bounds.height - diameter * 0.11)
        CATransaction.commit()
    }

    func move(to degrees: Double, playing: Bool, reduced: Bool) {
        let radians = -degrees * .pi / 180
        guard target != radians || self.reduced != reduced else { return }
        // Retarget from the visible arm, including when a seek reverses mid-transition.
        let visible = arm.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double ?? target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arm.transform = CATransform3DMakeRotation(radians, 0, 0, 1)
        arm.removeAnimation(forKey: "swing")
        if let visible, !reduced {
            let swing = CABasicAnimation(keyPath: "transform.rotation.z")
            swing.fromValue = visible
            swing.toValue = radians
            swing.duration = self.playing == playing ? 0.25 : 0.7
            swing.timingFunction = CAMediaTimingFunction(name: .easeOut)
            arm.add(swing, forKey: "swing")
        }
        target = radians
        self.playing = playing
        self.reduced = reduced
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct VinylTonearm: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 55)
            let pivot = CGPoint(x: 8, y: 11)
            let metal = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color(white: 0.28), Color(white: 0.84), Color(white: 0.42)]),
                startPoint: CGPoint(x: 5, y: 10), endPoint: CGPoint(x: 11, y: 10)
            )
            // The tube, counterweight and headshell share one bearing.
            var tube = Path()
            tube.move(to: CGPoint(x: 8, y: 3))
            tube.addLine(to: CGPoint(x: 8, y: 36))
            tube.addQuadCurve(to: CGPoint(x: 10.5, y: 41), control: CGPoint(x: 8, y: 39))
            tube.addQuadCurve(to: CGPoint(x: 11, y: 46), control: CGPoint(x: 12.5, y: 43))
            context.stroke(tube, with: .color(Color(white: 0.26)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
            context.translateBy(x: -0.22, y: 0)
            context.stroke(tube, with: .color(Color(white: 0.82)), lineWidth: 0.52)
            context.translateBy(x: 0.22, y: 0)
            context.fill(Path(roundedRect: CGRect(x: 5.8, y: 1, width: 4.4, height: 6), cornerRadius: 0.65), with: metal)
            context.fill(Path(ellipseIn: CGRect(x: 4.8, y: 7.8, width: 6.4, height: 6.4)), with: metal)
            context.fill(Path(ellipseIn: CGRect(x: pivot.x - 1.8, y: pivot.y - 1.8, width: 3.6, height: 3.6)),
                         with: .color(Color(white: 0.17)))
            context.translateBy(x: 11.2, y: 45)
            context.rotate(by: .degrees(18))
            let shell = Path(roundedRect: CGRect(x: -1.3, y: 0, width: 2.6, height: 6.3), cornerRadius: 0.55)
            context.fill(shell, with: .color(Color(white: 0.20)))
            context.stroke(shell, with: .color(Color(white: 0.52)), lineWidth: 0.22)
            var lift = Path()
            lift.move(to: CGPoint(x: 1, y: 2))
            lift.addLine(to: CGPoint(x: 3.4, y: 1.3))
            context.stroke(lift, with: .color(Color(white: 0.78)), lineWidth: 0.48)
        }
        .shadow(color: .black.opacity(0.55), radius: 2, y: 3)
        .accessibilityHidden(true)
    }
}
