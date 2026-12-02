import SwiftUI
import UIKit

struct FullScreenPlayerArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artwork = LocalArtworkImageState()

    let url: URL?
    let compact: Bool
    let blendArtwork: Bool
    let transition: PlaybackSnapshot.ArtworkTransition?
    let onResolved: (URL) -> Void

    var body: some View {
        let allowsBlend = blendArtwork && !reduceMotion
        ArtworkSurface(
            image: artwork.displayed(for: url, retainsArtworkWhileLoading: true)?.image,
            compact: compact, allowsBlend: allowsBlend,
            blendDuration: transition?.to == url ? transition?.duration : nil
        )
        .task(id: url) {
            guard let url else {
                artwork.resolve(nil, for: nil)
                return
            }
            let image = await LocalArtworkImageState.thumbnail(at: url, maxPixelSize: 1024)
            guard !Task.isCancelled else { return }
            artwork.resolve(image, for: url)
            onResolved(url)
        }
    }
}

private struct ArtworkSurface: UIViewRepresentable {
    let image: CGImage?
    let compact: Bool
    let allowsBlend: Bool
    let blendDuration: Double?

    func makeUIView(context: Context) -> FullScreenArtworkView {
        FullScreenArtworkView(frame: .zero)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: FullScreenArtworkView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: FullScreenArtworkView, context: Context) {
        view.setArtwork(image, allowsBlend: allowsBlend, duration: blendDuration)
        let shadowOpacity: Float = compact ? 0 : 0.35
        if view.layer.shadowOpacity != shadowOpacity {
            context.animate { view.layer.shadowOpacity = shadowOpacity }
        }
    }
}

final class FullScreenArtworkView: UIView {
    private static let radius: CGFloat = 14
    private let cover = UIView()
    private let picture = UIImageView()
    private let placeholder = UIImageView(image: UIImage(systemName: "music.note"))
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

    func setArtwork(_ image: CGImage?, allowsBlend: Bool, duration: Double?) {
        if !allowsBlend { cover.layer.removeAnimation(forKey: kCATransition) }
        guard !hasArtworkState || displayedImage !== image else { return }

        cover.layer.removeAnimation(forKey: kCATransition)
        if hasArtworkState, allowsBlend, let duration {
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
    }
}
