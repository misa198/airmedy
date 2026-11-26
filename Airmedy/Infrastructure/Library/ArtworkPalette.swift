import CoreGraphics
import Foundation
import ImageIO

/// Reads cached artwork and extracts its palette off the caller's actor.
nonisolated struct ArtworkPaletteReader: ArtworkPaletteExtractor {
    let directory: URL

    @concurrent func palette(for key: String) async throws -> ThemeColors? {
        try Task.checkCancellation()
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 64,
              parts[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              ["jpg", "png", "webp"].contains(parts[1]) else { return nil }
        let url = directory.appendingPathComponent(key)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let pixels = Self.pixels(source, maxSize: 64), let sample = Self.pixels(source, maxSize: 24) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        return ArtworkPalette.extract(pixels: pixels, backdropPixels: sample)
    }

    /// Opaque-enough RGBA pixels of a thumbnail fitting `maxSize`, like desktop
    /// `downsample` + `collectPixels` (alpha below 50% is skipped).
    static func pixels(_ source: CGImageSource, maxSize: Int) -> [ArtworkPalette.RGB]? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
        ] as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var pixels: [ArtworkPalette.RGB] = []
        pixels.reserveCapacity(width * height)
        for offset in stride(from: 0, to: bytes.count, by: 4) where bytes[offset + 3] >= 128 {
            pixels.append(.init(r: bytes[offset], g: bytes[offset + 1], b: bytes[offset + 2]))
        }
        return pixels
    }
}

/// Palette rules ported from desktop `internal/infra/artwork/palette.go`: 3-cluster
/// k-means (10 iterations) with farthest-point seeds, then Vibrant/Dominant/Muted.
nonisolated enum ArtworkPalette {
    struct RGB: Equatable, Sendable {
        var r: UInt8
        var g: UInt8
        var b: UInt8
    }

    static let fallback = ThemeColors(vibrant: "#E11D48", muted: "#6B7280", dominant: "#1F2937", backdrop: "#1F2937")

    static func extract(pixels: [RGB], backdropPixels: [RGB]) -> ThemeColors {
        guard !pixels.isEmpty else { return fallback }
        let backdrop = average(backdropPixels)
        let centers = kMeans(pixels, k: 3, iterations: 10)
        var counts = [Int](repeating: 0, count: centers.count)
        for pixel in pixels { counts[nearest(pixel, centers)] += 1 }
        let vibrant = mostVibrant(centers, counts: counts)
        let dominant = largest(counts)
        return ThemeColors(vibrant: hex(centers[vibrant]),
                           muted: hex(muted(centers, counts: counts, vibrant: vibrant, dominant: dominant, backdrop: backdrop)),
                           dominant: hex(centers[dominant]), backdrop: hex(backdrop))
    }

    static func average(_ pixels: [RGB]) -> RGB {
        guard !pixels.isEmpty else { return RGB(r: 0, g: 0, b: 0) }
        var r = 0, g = 0, b = 0
        for pixel in pixels { r += Int(pixel.r); g += Int(pixel.g); b += Int(pixel.b) }
        let count = pixels.count
        return RGB(r: UInt8(r / count), g: UInt8(g / count), b: UInt8(b / count))
    }

    static func kMeans(_ pixels: [RGB], k requested: Int, iterations: Int) -> [RGB] {
        let k = min(requested, pixels.count)
        guard k > 0 else { return [] }
        // Spread seeds across the color space so large flat backgrounds cannot
        // initialize every cluster to the same color.
        var centers = [RGB](repeating: pixels[0], count: k)
        for index in stride(from: 1, to: k, by: 1) {
            var best = -1
            for pixel in pixels {
                let distance = squaredDistance(pixel, centers[nearest(pixel, Array(centers[..<index]))])
                if distance > best { centers[index] = pixel; best = distance }
            }
        }
        var assignments = [Int](repeating: -1, count: pixels.count)
        for _ in 0..<iterations {
            var changed = false
            for (index, pixel) in pixels.enumerated() {
                let center = nearest(pixel, centers)
                if assignments[index] != center { assignments[index] = center; changed = true }
            }
            guard changed else { break }
            var sums = [(Int, Int, Int)](repeating: (0, 0, 0), count: k)
            var counts = [Int](repeating: 0, count: k)
            for (index, pixel) in pixels.enumerated() {
                let center = assignments[index]
                sums[center].0 += Int(pixel.r); sums[center].1 += Int(pixel.g); sums[center].2 += Int(pixel.b)
                counts[center] += 1
            }
            for index in centers.indices where counts[index] > 0 {
                centers[index] = RGB(r: UInt8(sums[index].0 / counts[index]), g: UInt8(sums[index].1 / counts[index]),
                                     b: UInt8(sums[index].2 / counts[index]))
            }
        }
        return centers
    }

    static func nearest(_ pixel: RGB, _ centers: [RGB]) -> Int {
        var best = 0, bestDistance = Int.max
        for (index, center) in centers.enumerated() {
            let distance = squaredDistance(pixel, center)
            if distance < bestDistance { best = index; bestDistance = distance }
        }
        return best
    }

    /// Clusters under 0.4% of pixels are ignored; colorfulness is damped below 2%.
    static func mostVibrant(_ centers: [RGB], counts: [Int]) -> Int {
        let total = counts.reduce(0, +)
        var best = largest(counts), bestScore = -1.0
        for (index, center) in centers.enumerated() {
            let ratio = Double(counts[index]) / Double(total)
            if ratio < 0.004 { continue }
            let score = vibrance(center) * min(1, (ratio / 0.02).squareRoot())
            if score > bestScore { best = index; bestScore = score }
        }
        return best
    }

    static func largest(_ counts: [Int]) -> Int {
        var best = 0, bestCount = -1
        for (index, count) in counts.enumerated() where count > bestCount { best = index; bestCount = count }
        return best
    }

    /// The prominent remaining cluster, or the backdrop when it covers under 2%.
    static func muted(_ centers: [RGB], counts: [Int], vibrant: Int, dominant: Int, backdrop: RGB) -> RGB {
        var best = -1, bestCount = -1, total = 0
        for (index, count) in counts.enumerated() {
            total += count
            if index != vibrant, index != dominant, count > bestCount { best = index; bestCount = count }
        }
        return best == -1 || bestCount * 50 < total ? backdrop : centers[best]
    }

    /// HSV saturation × value.
    static func vibrance(_ color: RGB) -> Double {
        let r = Double(color.r) / 255, g = Double(color.g) / 255, b = Double(color.b) / 255
        let maximum = max(r, g, b), minimum = min(r, g, b)
        guard maximum > 0 else { return 0 }
        return (maximum - minimum) / maximum * maximum
    }

    static func hex(_ color: RGB) -> String {
        String(format: "#%02X%02X%02X", color.r, color.g, color.b)
    }

    private static func squaredDistance(_ a: RGB, _ b: RGB) -> Int {
        let dr = Int(a.r) - Int(b.r), dg = Int(a.g) - Int(b.g), db = Int(a.b) - Int(b.b)
        return dr * dr + dg * dg + db * db
    }
}
