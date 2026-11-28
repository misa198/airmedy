import Foundation

/// Artwork-derived colors (desktop `domain.ThemeColors`), as uppercase `#RRGGBB`.
nonisolated struct ThemeColors: Sendable, Equatable {
    /// Colorfulness weighted by cluster area.
    var vibrant: String
    /// Prominent remaining cluster, or the backdrop.
    var muted: String
    /// Largest cluster by pixel count.
    var dominant: String
    /// Mean color of a 24×24 artwork sample.
    var backdrop: String
}
