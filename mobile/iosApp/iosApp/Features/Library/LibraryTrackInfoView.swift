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
            }
        }
    }

    let title: String
    let artworkURL: URL?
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

    var body: some View {
        NavigationStack {
            Group {
                if let info {
                    ThemedList {
                        VStack(spacing: 12) {
                            ArtworkCard(url: info.artworkURL)
                                .frame(maxWidth: 220)
                                .accessibilityHidden(true)
                            Text(info.title).font(.title2.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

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
}
