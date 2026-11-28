import SwiftUI

/// Opens the track info drawer. Equality follows `id`, so re-rendering the
/// provider with the same owner does not invalidate environment readers.
struct OpenTrackInfoAction: Equatable {
    let id: ObjectIdentifier
    let handler: (Track) -> Void

    func callAsFunction(_ track: Track) { handler(track) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension EnvironmentValues {
    @Entry var openTrackInfo: OpenTrackInfoAction? = nil
}

struct TrackInfoSelection: View {
    let track: Track
    let library: LibraryService?
    @State private var loaded: Track?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let loaded {
                TrackInfoDrawer(track: loaded, library: library)
            } else if unavailable {
                EmptyPlaceholder(systemImage: "info.circle", message: "common.error")
                    .frame(maxHeight: .infinity)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Keep the previous track visible while the next one loads so switching
        // tracks does not flash the loading state.
        .task(id: track) {
            guard let library else {
                loaded = track
                unavailable = false
                return
            }
            for await snapshot in await library.updates() where !snapshot.busy {
                do {
                    let result = try await library.trackInfo(id: track.id)
                    guard !Task.isCancelled else { return }
                    loaded = result
                    unavailable = result == nil
                } catch {
                    guard !Task.isCancelled else { return }
                    loaded = nil
                    unavailable = true
                }
            }
        }
    }
}

private struct TrackInfoDrawer: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    let track: Track
    let library: LibraryService?

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                TrackInfoArtwork(key: track.artworkKey, library: library)
                    .padding(.vertical, 8)
                summary(track)
                details(track)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
        }
        .foregroundStyle(palette.text)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trackInfo.details")
    }

    private func summary(_ track: Track) -> some View {
        VStack(spacing: 6) {
            Text(TrackInfoDetails.title(for: track) ?? String(localized: "library.unknown_title", locale: locale))
                .font(.system(size: 16, weight: .bold))
                .textSelection(.enabled)
            let artist = track.rawAlbumArtistNames.isEmpty
                ? String(localized: "library.unknown_artist", locale: locale) : track.rawAlbumArtistNames
            Text(track.albumTitle.isEmpty ? artist : "\(artist) • \(track.albumTitle)")
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .textSelection(.enabled)
            if let quality = AudioQuality(track: track) {
                qualityBadge(quality)
                    .padding(.top, 8)
            }
        }
        .multilineTextAlignment(.center)
    }

    private func details(_ track: Track) -> some View {
        let rows = TrackInfoDetails.rows(for: track, locale: locale)
        return VStack(alignment: .leading, spacing: 0) {
            Text("track_info.details")
                .font(.system(size: 12, weight: .bold))
                .tracking(1)
                .textCase(.uppercase)
                .foregroundStyle(palette.muted)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows, id: \.key) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(LocalizedStringKey(row.key))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    Text(row.value)
                        .fontWeight(.semibold)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .font(.system(size: 12))
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(row.key)
                if row.key != rows.last?.key {
                    Rectangle().fill(palette.separator.opacity(0.35)).frame(height: 1)
                }
            }
        }
    }

    private func qualityBadge(_ quality: AudioQuality) -> some View {
        let badge: (LocalizedStringKey, String, Color) = switch quality {
        case .lossy: ("track_info.lossy", "music.note", palette.muted)
        case .lossless: ("track_info.lossless", "waveform", Color(red: 225/255, green: 29/255, blue: 72/255))
        case .hiRes: ("track_info.hi_res", "bolt.fill", .orange)
        case .dsd: ("track_info.dsd", "crown", .purple)
        }
        return Label(badge.0, systemImage: badge.1)
            .font(.system(size: 10, weight: .medium))
            .textCase(.uppercase)
            .foregroundStyle(badge.2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(badge.2.opacity(0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(badge.2.opacity(0.30)))
            .accessibilityIdentifier("trackInfo.quality")
    }
}

private struct TrackInfoArtwork: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: CGImage?
    @State private var hovering = false
    let key: String
    let library: LibraryService?

    var body: some View {
        ZStack {
            palette.surface
            palette.separator
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 56))
                    .foregroundStyle(palette.muted)
            }
        }
        .frame(width: 192, height: 192)
        .clipShape(.rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.separator))
        .compositingGroup()
        .scaleEffect(hovering && !reduceMotion ? 1.02 : 1)
        .shadow(color: .black.opacity(0.30), radius: 16, y: 9)
        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.3), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityHidden(true)
        // Keep the previous artwork until the next key resolves to avoid a placeholder flash.
        .task(id: key) {
            guard !key.isEmpty, let library else {
                image = nil
                return
            }
            let data = try? await library.artwork(for: key, size: .medium)
            let decoded: CGImage? = if let data { await LibraryCellArtwork.decode(data) } else { nil }
            guard !Task.isCancelled else { return }
            image = decoded
        }
    }
}

enum TrackInfoDetails {
    static func title(for track: Track) -> String? {
        if !track.title.isEmpty { return track.title }
        guard !track.path.isEmpty else { return nil }
        let filename = (track.path as NSString).lastPathComponent
        return filename.isEmpty ? nil : (filename as NSString).deletingPathExtension
    }

    static func rows(for track: Track, locale: Locale) -> [(key: String, value: String)] {
        func number(_ value: Int) -> String { value == 0 ? "" : String(value) }
        func position(_ index: Int, total: Int, showTotal: Bool) -> String {
            showTotal ? "\(index) / \(total)" : number(index)
        }
        let duration = Duration.seconds(max(0, track.duration)).formatted(.time(pattern: .minuteSecond).locale(locale))
        let sampleRate = (Double(track.sampleRate) / 1000).formatted(
            .number.precision(.fractionLength(0...4)).locale(locale)
        )
        let rows: [(String, String)] = [
            ("track_info.artist", track.rawArtistNames),
            ("track_info.genre", track.rawGenreNames),
            ("track_info.year", number(track.releaseYear)),
            ("track_info.composer", track.rawComposerNames),
            ("track_info.disc", position(track.discNumber, total: track.totalDiscs, showTotal: track.totalDiscs > 1)),
            ("track_info.track", position(track.trackNumber, total: track.totalTracks, showTotal: track.totalTracks > 0)),
            ("track_info.play_count", number(track.playCount)),
            ("track_info.label", track.label),
            ("track_table.releaseDate", track.releaseDate),
            ("track_table.originalDate", track.originalDate),
            ("track_info.copyright", track.copyright),
            ("track_info.isrc", track.isrc),
            ("track_info.duration", track.duration == 0 ? "" : duration),
            ("track_info.format", track.format.uppercased()),
            ("track_info.bitrate", track.bitrate == 0 ? "" : "\(track.bitrate) kbps"),
            ("track_info.sample_rate", track.sampleRate == 0 ? "" : "\(sampleRate) kHz"),
            ("track_info.bit_depth", track.bitDepth == 0 ? "" : "\(track.bitDepth)-bit"),
            ("track_info.codec", track.codec.uppercased()),
            ("track_info.bpm", number(track.bpm)),
            ("track_info.file_size", fileSize(track.fileSize, locale: locale)),
            ("track_info.file_path", track.path),
        ]
        return rows.filter { !$0.1.isEmpty }
    }

    private static func fileSize(_ bytes: Int64, locale: Locale) -> String {
        guard bytes > 0 else { return "" }
        var size = Double(bytes)
        let units = ["B", "KB", "MB", "GB"]
        var unit = 0
        while size >= 1024 && unit < units.count - 1 {
            size /= 1024
            unit += 1
        }
        return "\(size.formatted(.number.precision(.fractionLength(1)).locale(locale))) \(units[unit])"
    }
}

#Preview {
    TrackInfoDrawer(track: Track(title: "Example track", albumTitle: "Example album", releaseDate: "2026",
                                 duration: 240, sampleRate: 96_000, bitDepth: 24, format: "flac",
                                 rawAlbumArtistNames: "Example artist"), library: nil)
        .frame(width: 320, height: 640)
}
