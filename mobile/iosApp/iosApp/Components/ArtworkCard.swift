import SwiftUI

struct ArtworkCard: View {
    var image: Image?
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)

        shape
            .fill(colors.glassElevated)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 36))
                        .foregroundStyle(colors.textMuted)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(colors.borderGlass, lineWidth: 1)
            }
            .accessibilityHidden(true)
    }
}
