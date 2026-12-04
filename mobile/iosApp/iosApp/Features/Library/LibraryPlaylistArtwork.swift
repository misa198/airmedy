import SwiftUI

struct LibraryPlaylistArtwork: View {
    @Environment(\.airmedyColors) private var colors

    let playlist: LibraryPlaylist
    let maxPixelSize: Int
    let cornerRadius: CGFloat
    let placeholderSize: CGFloat

    var body: some View {
        let urls = playlist.artworkURLs

        Group {
            if urls.count == 4 {
                mosaic(urls)
            } else {
                ArtworkCard(url: urls.first, maxPixelSize: maxPixelSize, cornerRadius: cornerRadius,
                            placeholderSize: placeholderSize, placeholderSymbol: playlist.isFavorites ? "star.fill" : "music.note.list")
            }
        }
        .accessibilityHidden(true)
    }

    private func mosaic(_ urls: [URL]) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return GeometryReader { geometry in
            let side = geometry.size.width / 2
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    tile(urls[0], side: side)
                    tile(urls[1], side: side)
                }
                GridRow {
                    tile(urls[2], side: side)
                    tile(urls[3], side: side)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .background(colors.glassElevated, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(colors.borderGlass) }
    }

    private func tile(_ url: URL, side: CGFloat) -> some View {
        LocalArtworkImage(url: url, maxPixelSize: maxPixelSize / 2) { Color.clear }
            .frame(width: side, height: side)
            .clipped()
    }
}
