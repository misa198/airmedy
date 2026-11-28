import SwiftUI

struct DetailHeader<Hero: View>: View {
    @Environment(\.themePalette) private var palette

    let identifier: String
    var query: Binding<String>?
    let artworkColor: Color?
    var goBack: (() -> Void)?
    @ViewBuilder var hero: () -> Hero

    var body: some View {
        VStack(spacing: 16) {
            if goBack != nil || query != nil {
                // Grouping glass here can draw the input's background over its text editor.
                HStack {
                    if let goBack {
                        LiquidGlassIconButton(title: "common.back", systemImage: "chevron.backward", action: goBack)
                            .accessibilityIdentifier("\(identifier).back")
                    }
                    Spacer(minLength: 12)
                    if let query {
                        LiquidGlassInput(placeholder: "sidebar.search", text: query, kind: .search,
                                         fieldIdentifier: "\(identifier).search")
                            .frame(maxWidth: 240)
                    }
                }
            }
            hero()
        }
        .padding(.vertical, 24)
        .padding(.horizontal, DetailHeroMetrics.horizontalPadding)
        .background {
            LinearGradient(colors: [artworkColor?.opacity(0.15) ?? palette.surface, .clear],
                           startPoint: .top, endPoint: .bottom)
        }
    }
}

enum DetailHeroMetrics {
    static let horizontalPadding: CGFloat = 24
    static let artworkSize: CGFloat = 202.8
    static let compactArtworkScale: CGFloat = 0.6
}

struct DetailHero<Subtitle: View, MenuButton: View>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var coverHovered = false
    @FocusState private var focusedCoverAction: CoverAction?

    private enum CoverAction: Hashable {
        case edit, remove
    }

    let title: Text
    let artwork: [CGImage?]
    let placeholder: String
    var year = 0
    var titleLineLimit = 2
    var artworkScale: CGFloat = 1
    let trackCount: Int
    let duration: Int?
    var albumCount: Int?
    var artworkCircular = false
    var showsArtwork = true
    var canPlay = false
    var play: (() -> Void)?
    var shuffle: (() -> Void)?
    var editCover: (() -> Void)? = nil
    var editCoverTitle: LocalizedStringKey = "playlist.edit_cover"
    var editCoverIdentifier = "playlistDetail.editCover"
    var removeCover: (() -> Void)? = nil
    var coverBusy = false
    var open: (() -> Void)?
    var openIdentifier = ""
    @ViewBuilder var subtitle: () -> Subtitle
    @ViewBuilder var menuButton: () -> MenuButton

    private var artworkSize: CGFloat { DetailHeroMetrics.artworkSize * artworkScale }

    private var coverRadius: CGFloat { artworkCircular ? artworkSize / 2 : 14 }

    var body: some View {
        HStack(alignment: .bottom, spacing: 24) {
            if showsArtwork {
                linkedCover
                    .accessibilityHidden(true)
                    .overlay {
                        if let editCover { coverActions(editCover: editCover) }
                    }
                    .detailArtworkFrame(cornerRadius: coverRadius, palette: palette)
            }

            VStack(alignment: .leading, spacing: 8) {
                linkedTitle
                    .font(.system(size: 32, weight: .bold))
                    .lineLimit(titleLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                subtitle()
                HStack(spacing: 12) {
                    if year > 0 { Label(year.formatted(.number.grouping(.never).locale(locale)), systemImage: "calendar") }
                    Label("album_detail.track_count \(trackCount)", systemImage: "music.note")
                    if let albumCount {
                        Label("artist_detail.album_count \(albumCount)", systemImage: "opticaldisc")
                    }
                    if let duration {
                        Label(Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)
                            .locale(locale)), systemImage: "clock")
                    }
                }
                .font(.callout)
                .foregroundStyle(palette.muted)
                .lineLimit(1)

                if let play, let shuffle {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            LiquidGlassButton(title: "player.play", systemImage: "play.fill", action: play)
                                .materialActiveAppearance(.active)
                                .disabled(!canPlay)
                            LiquidGlassIconButton(title: "player.shuffle", systemImage: "shuffle", action: shuffle)
                                .disabled(!canPlay)
                            menuButton()
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: showsArtwork ? nil : artworkSize, alignment: .bottomLeading)
    }

    @ViewBuilder
    private var linkedTitle: some View {
        if let open {
            Button(action: open) { title }
                .buttonStyle(.plain)
                .accessibilityIdentifier(openIdentifier)
        } else {
            title
        }
    }

    @ViewBuilder
    private var linkedCover: some View {
        if let open {
            Button(action: open) { cover }
                .buttonStyle(StaticButtonStyle())
                .focusable(false)
        } else {
            cover
        }
    }

    private func coverActions(editCover: @escaping () -> Void) -> some View {
        let visible = coverHovered || focusedCoverAction != nil
        let backdrop = if artworkCircular {
            (artwork.first ?? nil) == nil ? palette.text.opacity(0.16) : Color.black.opacity(0.38)
        } else {
            palette.background.opacity(0.2)
        }
        return ZStack(alignment: .topTrailing) {
            Rectangle().fill(backdrop).opacity(visible ? 1 : 0)
                .allowsHitTesting(false)

            Button(action: editCover) {
                Image(systemName: "pencil")
                    .foregroundStyle(palette.background)
                    .frame(width: 28, height: 28)
                    .background(palette.text, in: Circle())
                    .opacity(visible ? 1 : 0)
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: artworkCircular ? .bottom : .bottomTrailing)
                    .contentShape(.rect(cornerRadius: coverRadius))
            }
            .buttonStyle(.plain)
            .focused($focusedCoverAction, equals: .edit)
            .accessibilityLabel(Text(editCoverTitle))
            .accessibilityIdentifier(editCoverIdentifier)
            .help(Text(editCoverTitle))

            if let removeCover {
                Button(action: removeCover) {
                    Image(systemName: "xmark")
                        .foregroundStyle(palette.background)
                        .frame(width: 28, height: 28)
                        .background(palette.text, in: Circle())
                        .opacity(visible ? 1 : 0)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focused($focusedCoverAction, equals: .remove)
                .accessibilityLabel("playlist.remove_cover")
                .accessibilityIdentifier("playlistDetail.removeCover")
                .help("playlist.remove_cover")
                .padding(6)
            }
        }
        .disabled(coverBusy)
        .onHover { coverHovered = $0 }
        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: ArtworkCard.hoverDuration),
                   value: visible)
    }

    @ViewBuilder
    private var cover: some View {
        if artwork.count == 4, artwork.contains(where: { $0 != nil }) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    DetailArtworkTile(artwork: artwork[0], placeholder: placeholder, size: artworkSize / 2)
                    DetailArtworkTile(artwork: artwork[1], placeholder: placeholder, size: artworkSize / 2)
                }
                GridRow {
                    DetailArtworkTile(artwork: artwork[2], placeholder: placeholder, size: artworkSize / 2)
                    DetailArtworkTile(artwork: artwork[3], placeholder: placeholder, size: artworkSize / 2)
                }
            }
        } else {
            DetailArtworkTile(artwork: artwork.first ?? nil, placeholder: placeholder, size: artworkSize)
        }
    }
}

struct DetailArtworkTile: View {
    @Environment(\.themePalette) private var palette
    let artwork: CGImage?
    let placeholder: String
    let size: CGFloat

    var body: some View {
        Group {
            if let artwork {
                Image(decorative: artwork, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: placeholder)
                    .font(.system(size: size * 60 / DetailHeroMetrics.artworkSize))
                    .foregroundStyle(palette.muted)
            }
        }
        .frame(width: size, height: size)
        .clipped()
    }
}

extension View {
    func detailArtworkFrame(cornerRadius: CGFloat, palette: ThemePalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return background(palette.text.opacity(0.05))
            .clipShape(shape)
            .overlay { shape.strokeBorder(palette.separator).allowsHitTesting(false) }
    }
}
