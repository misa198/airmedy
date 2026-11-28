import SwiftUI

struct TrackCard: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var hoveredArtist: String?
    @State private var albumHovered = false
    let track: Track
    let library: LibraryService?
    let openArtist: (ArtistReference) -> Void
    let openAlbum: (String, String) -> Void
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkCard(artworkKey: track.artworkKey, title: track.albumTitle, library: library, hovering: hovering,
                        openAlbum: track.albumID.map { id in { openAlbum(id, track.albumTitle) } }, play: play)
                .padding(.bottom, 12)
            Text(track.title.isEmpty ? URL(fileURLWithPath: track.path).lastPathComponent : track.title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .padding(.bottom, 4)
            HStack(spacing: 4) {
                Image(systemName: "person")
                    .foregroundStyle(palette.text.opacity(0.6))
                if track.artists.isEmpty {
                    Text(track.rawArtistNames.isEmpty ? String(localized: "library.unknown_artist") : track.rawArtistNames)
                        .foregroundStyle(palette.text.opacity(0.6))
                } else {
                    ForEach(track.artists.indices, id: \.self) { index in
                        let artist = track.artists[index]
                        if index > 0 { Text(",").foregroundStyle(palette.text.opacity(0.6)) }
                        Button { openArtist(artist) } label: {
                            Text(artist.name)
                                .foregroundStyle(hoveredArtist == artist.id ? palette.accent : palette.text.opacity(0.6))
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: hoveredArtist)
                        }
                        .buttonStyle(.plain)
                        .onHover { hoveredArtist = $0 ? artist.id : nil }
                    }
                }
            }
            .padding(.bottom, 2)
            if !track.albumTitle.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "opticaldisc")
                        .foregroundStyle(palette.text.opacity(0.48))
                    if let id = track.albumID {
                        Button { openAlbum(id, track.albumTitle) } label: {
                            Text(track.albumTitle)
                                .foregroundStyle(albumHovered ? palette.accent : palette.text.opacity(0.48))
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: albumHovered)
                        }
                        .buttonStyle(.plain)
                        .onHover { albumHovered = $0 }
                    } else {
                        Text(track.albumTitle)
                            .foregroundStyle(palette.text.opacity(0.48))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.system(size: 12))
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .truncationMode(.tail)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
