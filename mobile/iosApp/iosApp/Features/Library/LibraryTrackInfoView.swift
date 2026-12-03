import OSLog
import SwiftUI

struct LibraryTrackInfo: Sendable {
    struct Field: Sendable {
        let label: LocalizedStringResource
        let value: Value
    }

    enum Value: Equatable, Sendable {
        case text(String)
        case number(Int)
        case position(Int, total: Int)
        case duration(Int)
        case bytes(Int)
        case bitrate(Int)
        case sampleRate(Int)
        case bitDepth(Int)
        case tempo(Int)

        func formatted(locale: Locale) -> String {
            let number = IntegerFormatStyle<Int>.number.locale(locale)
            switch self {
            case .text(let value): return value
            case .number(let value): return value.formatted(number)
            case .position(let value, let total):
                let current = value.formatted(number)
                return total > 0 ? "\(current) / \(total.formatted(number))" : current
            case .duration(let value): return LibraryAlbum.durationText(value, locale: locale)
            case .bytes(let value): return Int64(value).formatted(.byteCount(style: .file).locale(locale))
            case .bitrate(let value): return "\(value.formatted(number)) kbps"
            case .sampleRate(let value):
                let rate = (Double(value) / 1_000).formatted(.number.precision(.fractionLength(0...3)).locale(locale))
                return "\(rate) kHz"
            case .bitDepth(let value): return "\(value.formatted(number))-bit"
            case .tempo(let value): return "\(value.formatted(number)) BPM"
            }
        }
    }

    let title: String
    let subtitle: String
    let artworkURL: URL?
    let quality: PlaybackItem.AudioQuality.Tier?
    let fields: [Field]
}

struct LibraryTrackInfoView: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @State private var info: LibraryTrackInfo?
    @State private var isLoaded = false

    let trackID: String

    private let headerSpacing: CGFloat = 8
    private let artworkTitleSpacing: CGFloat = 22

    var body: some View {
        NavigationStack {
            Group {
                if let info {
                    ThemedList {
                        Section {
                            header(info)
                                .listRowInsets(EdgeInsets(top: 0, leading: LibraryDetailLayout.horizontalPadding,
                                                        bottom: 0, trailing: LibraryDetailLayout.horizontalPadding))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                        .listSectionMargins(.horizontal, 0)

                        Section {
                            ForEach(Array(info.fields.enumerated()), id: \.offset) { _, field in
                                LabeledContent {
                                    Text(field.value.formatted(locale: locale))
                                        .textSelection(.enabled)
                                } label: {
                                    Text(field.label)
                                }
                            }
                        }
                    }
                    .contentMargins(.top, 0, for: .scrollContent)
                    .listSectionSpacing(artworkTitleSpacing)
                } else if isLoaded {
                    ContentUnavailableView("track_info_unavailable", systemImage: "music.note")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background)
            .navigationTitle(Text("track_context_track_info"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: { Text("close") }
                }
            }
        }
        .task(id: syncModel?.libraryRevision) {
            do {
                let result = try await syncModel?.libraryTrackInfo(trackID: trackID)
                try Task.checkCancellation()
                info = result
            } catch {
                guard !Task.isCancelled else { return }
                info = nil
                Log.sync.error("Unable to load track info: \(String(describing: error))")
            }
            isLoaded = true
        }
    }

    private func header(_ info: LibraryTrackInfo) -> some View {
        VStack(spacing: headerSpacing) {
            ArtworkCard(url: info.artworkURL, maxPixelSize: 1024, cornerRadius: 16)
                .frame(maxWidth: LibraryDetailLayout.artworkWidth)
                .padding(.bottom, artworkTitleSpacing - headerSpacing)
                .accessibilityHidden(true)
            Text(info.title)
                .font(LibraryDetailLayout.titleFont)
                .foregroundStyle(colors.textMain)
                .accessibilityAddTraits(.isHeader)
            if !info.subtitle.isEmpty {
                Text(info.subtitle)
                    .font(LibraryDetailLayout.subtitleFont)
                    .foregroundStyle(colors.textMuted)
            }
            if let quality = info.quality {
                qualityBadge(quality)
                    .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private func qualityBadge(_ quality: PlaybackItem.AudioQuality.Tier) -> some View {
        let style: (title: LocalizedStringKey, symbol: String, foreground: Color, background: Color, border: Color)
        switch quality {
        case .lossy:
            style = ("track_info_quality_lossy", "music.note", colors.textMain.opacity(0.5),
                     colors.textMain.opacity(0.08), colors.textMain.opacity(0.15))
        case .lossless:
            style = ("track_info_quality_lossless", "waveform", colors.primary,
                     colors.primary.opacity(0.1), colors.primary.opacity(0.2))
        case .hiRes:
            style = ("track_info_quality_hi_res", "bolt.fill", colors.qualityHiRes,
                     colors.qualityHiRes.opacity(0.1), colors.qualityHiRes.opacity(0.3))
        case .dsd:
            style = ("track_info_quality_dsd", "crown.fill", colors.qualityDsd,
                     colors.qualityDsdSurface.opacity(0.1), colors.qualityDsd.opacity(0.3))
        }
        return HStack(spacing: 4) {
            Image(systemName: style.symbol)
                .accessibilityHidden(true)
            Text(style.title)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(style.foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(style.background, in: .capsule)
        .overlay { Capsule().strokeBorder(style.border) }
    }
}
