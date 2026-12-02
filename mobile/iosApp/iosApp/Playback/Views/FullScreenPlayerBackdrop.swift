import SwiftUI

struct FullScreenPlayerBackdrop: View {
    let artworkURL: URL?
    let livingStyle: LivingArtworkStyleOption?

    @Environment(\.airmedyColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artwork: CGImage?
    @State private var tint: Color?

    private var maxPixelSize: Int {
        switch livingStyle {
        case .mesh: 64
        case .blurred: 1024
        case nil: 24
        }
    }

    var body: some View {
        ZStack {
            colors.playerBackdrop
            (tint ?? .clear)
                .opacity(0.4)
                .animation(reduceMotion ? nil : .easeInOut(duration: 1.5), value: tint)
            switch livingStyle {
            case .mesh:
                LivingArtworkBackground(reduceMotion: reduceMotion, artwork: artwork)
            case .blurred:
                if let artwork {
                    BlurredArtworkBackground(reduceMotion: reduceMotion, artwork: artwork)
                }
            case nil:
                EmptyView()
            }
        }
        .task(id: Request(url: artworkURL, maxPixelSize: maxPixelSize)) {
            guard let artworkURL else {
                artwork = nil
                tint = nil
                return
            }
            let image = await LocalArtworkImageState.thumbnail(at: artworkURL, maxPixelSize: maxPixelSize)
            let color = await Self.backdropTint(for: image)
            guard !Task.isCancelled else { return }
            artwork = livingStyle == nil ? nil : image
            tint = color
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Request: Equatable {
        let url: URL?
        let maxPixelSize: Int
    }

    /// Matches the macOS backdrop's average of visible pixels from a 24px sample.
    @concurrent static func backdropTint(for image: CGImage?) async -> Color? {
        guard let image, !Task.isCancelled,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let size = 24
        guard let bitmap = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                     bytesPerRow: size * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = bitmap.data else { return nil }
        bitmap.interpolationQuality = .low
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var red = 0, green = 0, blue = 0, count = 0
        for offset in stride(from: 0, to: size * size * 4, by: 4) where pixels[offset + 3] >= 128 {
            red += Int(pixels[offset])
            green += Int(pixels[offset + 1])
            blue += Int(pixels[offset + 2])
            count += 1
        }
        guard count > 0 else { return nil }
        let scale = Double(count * 255)
        return Color(.sRGB, red: Double(red) / scale, green: Double(green) / scale, blue: Double(blue) / scale)
    }
}
