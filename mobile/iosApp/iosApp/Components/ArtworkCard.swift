import SwiftUI

struct ArtworkCard: View {
    let url: URL?
    var maxPixelSize = 512
    var cornerRadius: CGFloat = 10
    var placeholderSize: CGFloat = 36
    var placeholderSymbol = "music.note"
    var isCircular = false
    var retainsArtworkWhileLoading = false
    var replacementAnimation: Animation? = nil
    var onResolved: ((URL) -> Void)? = nil
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        if isCircular {
            artwork(in: Circle())
        } else {
            artwork(in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    private func artwork(in shape: some InsettableShape) -> some View {
        shape
            .fill(colors.glassElevated)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                LocalArtworkImage(url: url, maxPixelSize: maxPixelSize,
                                  retainsArtworkWhileLoading: retainsArtworkWhileLoading,
                                  replacementAnimation: replacementAnimation, onResolved: onResolved) {
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: placeholderSize))
                        .foregroundStyle(colors.textMuted)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(colors.borderGlass, lineWidth: 1)
            }
    }
}
