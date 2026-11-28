import SwiftUI

struct MiniPlayerFavoriteButton: View {
    @Environment(\.themePalette) private var palette
    let player: PlaybackModel

    var body: some View {
        let selected = player.snapshot.current?.isFavorite == true
        let label: LocalizedStringKey = selected ? "context_menu.remove_from_favorites" : "context_menu.add_to_favorites"
        return Button {
            if let id = player.snapshot.current?.id { player.toggleFavorite(id) }
        } label: {
            Image(systemName: selected ? "star.fill" : "star")
                .font(.system(size: 17))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text.opacity(selected ? 0.7 : 0.4))
        .disabled(!player.canToggleFavorite)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("miniPlayer.favorite")
        .miniPlayerControlBounds()
    }
}
