import ImageIO
import SwiftUI

struct DiscCard: View {
    let title: String
    let subtitle: String
    let artworkURL: URL?

    @Environment(\.airmedyColors) private var colors
    @State private var artwork: (url: URL, image: CGImage)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkCard(image: artwork.flatMap { artwork in
                artwork.url == artworkURL ? Image(decorative: artwork.image, scale: 1) : nil
            })

            Text(title)
                .font(.body.bold())
                .foregroundStyle(colors.textMain)
                .padding(.top, 8)
                .padding(.horizontal, 2)

            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(colors.textMuted)
                .padding(.top, 2)
                .padding(.horizontal, 2)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .task(id: artworkURL) {
            guard let artworkURL else {
                artwork = nil
                return
            }
            let image = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(artworkURL as CFURL, nil) else { return nil }
                let options = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            }.value
            guard !Task.isCancelled else { return }
            artwork = image.map { (artworkURL, $0) }
        }
    }
}
