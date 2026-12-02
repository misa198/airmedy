import SwiftUI
import UIKit

struct FullScreenPlayerArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artwork = LocalArtworkImageState()
    @State private var hasResolvedArtwork = false
    @State private var entryArtwork: (transitionID: Int, image: CGImage)?

    let url: URL?
    let compact: Bool
    let blendArtwork: Bool
    let isEntering: Bool
    let transition: PlaybackSnapshot.ArtworkTransition?
    let onResolved: (URL) -> Void

    var body: some View {
        let allowsBlend = blendArtwork && !reduceMotion
        let currentTransition = transition?.to == url ? transition : nil
        let entryBlend: FullScreenArtworkView.EntryBlend? = if let currentTransition, let entryArtwork,
                                                               currentTransition.id == entryArtwork.transitionID {
            .init(image: entryArtwork.image, elapsed: currentTransition.elapsed, duration: currentTransition.duration)
        } else {
            nil
        }
        ArtworkSurface(
            image: artwork.displayed(for: url, retainsArtworkWhileLoading: true)?.image,
            compact: compact, allowsBlend: allowsBlend, isResolved: url == nil || hasResolvedArtwork,
            blendDuration: currentTransition?.duration, entryBlend: entryBlend
        )
        .task(id: url) {
            guard !Task.isCancelled else { return }
            entryArtwork = nil
            guard let url else {
                artwork.resolve(nil, for: nil)
                return
            }
            async let incoming = LocalArtworkImageState.thumbnail(at: url, maxPixelSize: 1024)
            let outgoing: (transitionID: Int, image: CGImage)?
            if isEntering, allowsBlend, let currentTransition, currentTransition.elapsed < currentTransition.duration,
               let from = currentTransition.from, from != url,
               let image = await LocalArtworkImageState.thumbnail(at: from, maxPixelSize: 1024) {
                outgoing = (currentTransition.id, image)
            } else {
                outgoing = nil
            }
            let image = await incoming
            guard !Task.isCancelled else { return }
            if image != nil, let currentTransition, currentTransition.elapsed < currentTransition.duration {
                entryArtwork = outgoing
            }
            artwork.resolve(image, for: url)
            hasResolvedArtwork = true
            onResolved(url)
        }
        .onChange(of: currentTransition?.id) { _, id in
            if entryArtwork?.transitionID != id { entryArtwork = nil }
        }
    }
}

private struct ArtworkSurface: UIViewRepresentable {
    let image: CGImage?
    let compact: Bool
    let allowsBlend: Bool
    let isResolved: Bool
    let blendDuration: Double?
    let entryBlend: FullScreenArtworkView.EntryBlend?

    func makeUIView(context: Context) -> FullScreenArtworkView {
        FullScreenArtworkView(frame: .zero)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: FullScreenArtworkView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: FullScreenArtworkView, context: Context) {
        view.setArtwork(image, allowsBlend: allowsBlend, duration: blendDuration,
                        isResolved: isResolved, entryBlend: entryBlend)
        let shadowOpacity: Float = compact ? 0 : 0.35
        if view.layer.shadowOpacity != shadowOpacity {
            context.animate { view.layer.shadowOpacity = shadowOpacity }
        }
    }
}

final class FullScreenArtworkView: UIView {
    struct EntryBlend {
        let image: CGImage
        let elapsed: Double
        let duration: Double
    }

    private static let radius: CGFloat = 14
    private let cover = UIView()
    private let picture = UIImageView()
    private let placeholder = UIImageView(image: UIImage(systemName: "music.note"))
    private weak var outgoingPicture: UIImageView?
    private var displayedImage: CGImage?
    private var hasArtworkState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let colors = AirmedyColors.dark
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 24
        layer.shadowOffset = CGSize(width: 0, height: 12)

        cover.backgroundColor = UIColor(colors.glassElevated)
        cover.layer.cornerRadius = Self.radius
        cover.layer.cornerCurve = .continuous
        cover.layer.borderWidth = 1
        cover.layer.borderColor = UIColor(colors.borderGlass).cgColor
        cover.clipsToBounds = true

        picture.contentMode = .scaleAspectFill
        placeholder.contentMode = .scaleAspectFit
        placeholder.tintColor = UIColor(colors.textMuted)
        cover.addSubview(picture)
        cover.addSubview(placeholder)
        addSubview(cover)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        cover.frame = bounds
        picture.frame = cover.bounds
        let noteSize = min(bounds.width, bounds.height) * 0.25
        placeholder.bounds.size = CGSize(width: noteSize, height: noteSize)
        placeholder.center = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.radius).cgPath
    }

    func setArtwork(_ image: CGImage?, allowsBlend: Bool, duration: Double?,
                    isResolved: Bool = true, entryBlend: EntryBlend? = nil) {
        if !allowsBlend { cover.layer.removeAnimation(forKey: kCATransition) }
        if !allowsBlend || entryBlend == nil { outgoingPicture?.removeFromSuperview() }
        // A placeholder shown while the first file loads is only a loading state.
        guard isResolved, !hasArtworkState || displayedImage !== image else { return }

        outgoingPicture?.removeFromSuperview()
        cover.layer.removeAnimation(forKey: kCATransition)
        if hasArtworkState, allowsBlend, entryBlend == nil, let duration {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cover.layer.add(fade, forKey: kCATransition)
        }
        picture.image = image.map { UIImage(cgImage: $0) }
        placeholder.isHidden = image != nil
        displayedImage = image
        hasArtworkState = true

        if allowsBlend, image != nil, let entryBlend, entryBlend.elapsed < entryBlend.duration {
            resumeBlend(entryBlend)
        }
    }

    private func resumeBlend(_ blend: EntryBlend) {
        let outgoing = UIImageView(image: UIImage(cgImage: blend.image))
        outgoing.contentMode = picture.contentMode
        outgoing.frame = cover.bounds
        outgoing.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        outgoing.layer.opacity = 0
        cover.insertSubview(outgoing, aboveSubview: picture)
        outgoingPicture = outgoing

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = blend.duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Keep the original easing curve by starting it at the elapsed point.
        fade.beginTime = outgoing.layer.convertTime(CACurrentMediaTime(), from: nil) - blend.elapsed
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak outgoing] in outgoing?.removeFromSuperview() }
        outgoing.layer.add(fade, forKey: "opacity")
        CATransaction.commit()
    }
}
