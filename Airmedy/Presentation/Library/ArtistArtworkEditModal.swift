import SwiftUI
import UniformTypeIdentifiers

struct ArtistArtworkEditModal: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var query: String
    @State private var searchRequest: SearchRequest?
    @State private var searchState = SearchState.idle
    @State private var choosingFile = false
    @State private var editRequest: EditRequest?
    @State private var draft: Draft?
    @State private var editError: LocalizedStringKey?

    let artistID: String
    let currentArtwork: CGImage?
    let placeholder: String
    let library: LibraryService

    init(artistID: String, name: String, currentArtwork: CGImage?, placeholder: String, library: LibraryService) {
        self.artistID = artistID
        self.currentArtwork = currentArtwork
        self.placeholder = placeholder
        self.library = library
        _query = State(initialValue: name)
    }

    var body: some View {
        AppModal(title: "artist_artwork.edit", width: 540) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    preview("artist_artwork.current", artwork: currentArtwork)
                    if let draft { preview("artist_artwork.preview", artwork: draft.image) }
                    Spacer()
                    AppButton(title: "artist_artwork.choose_file") { choosingFile = true }
                        .disabled(editRequest != nil)
                        .accessibilityIdentifier("artistArtwork.chooseFile")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("artist_artwork.online").font(.headline)
                    HStack(spacing: 8) {
                        AppTextField(label: "artist_artwork.query", text: $query, symbol: "magnifyingglass",
                                     showsLabel: false, fieldIdentifier: "artistArtwork.query")
                        AppButton(title: "artist_artwork.search", prominent: true) { beginSearch() }
                            .disabled(trimmedQuery.isEmpty || trimmedQuery.utf8.count > 8192 || editRequest != nil)
                            .accessibilityIdentifier("artistArtwork.search")
                    }
                    searchResults.frame(height: 268).padding(.top, 12)
                }
                if let editError { Text(editError).foregroundStyle(palette.muted) }
            }
        } actions: {
            if editRequest != nil { ProgressView().controlSize(.small) }
            AppButton(title: "common.cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(editRequest == .save)
            AppButton(title: "common.save", prominent: true) { editRequest = .save }
                .disabled(draft == nil || editRequest != nil)
                .accessibilityIdentifier("artistArtwork.save")
        }
        .interactiveDismissDisabled(editRequest == .save)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.png, .jpeg]) { result in
            switch result {
            case .success(let url): editRequest = .local(url)
            case .failure: editError = "artist_artwork.file_error"
            }
        }
        .task(id: searchRequest) {
            if let searchRequest { await search(searchRequest) }
        }
        .task(id: editRequest) {
            if let editRequest { await edit(editRequest) }
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func preview(_ label: LocalizedStringKey, artwork: CGImage?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout.weight(.medium))
            DetailArtworkTile(artwork: artwork, placeholder: placeholder, size: 110)
                .detailArtworkFrame(cornerRadius: 55, palette: palette)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var searchResults: some View {
        switch searchState {
        case .idle:
            Color.clear.accessibilityHidden(true)
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            searchMessage("artist_artwork.search_error")
        case .loaded(let search) where !search.hasEnabledProviders:
            searchMessage("artist_artwork.no_providers")
        case .loaded(let search) where search.results.isEmpty && search.failedProviders:
            searchMessage("artist_artwork.search_error")
        case .loaded(let search) where search.results.isEmpty:
            Text("library.no_results")
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let search):
            VStack(alignment: .leading, spacing: 6) {
                if search.failedProviders { searchMessage("artist_artwork.partial_error") }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10, alignment: .top)], spacing: 12) {
                        ForEach(search.results.indices, id: \.self) { index in
                            let result = search.results[index]
                            ArtistArtworkResultTile(result: result, library: library, placeholder: placeholder,
                                                    selected: draft?.resultIndex == index && draft?.searchRequest == searchRequest,
                                                    canSelect: editRequest == nil) {
                                if let searchRequest { editRequest = .online(result, index, searchRequest) }
                            }
                        }
                    }
                }
                .id(searchRequest)
            }
        }
    }

    private func searchMessage(_ message: LocalizedStringKey) -> some View {
        Text(message).foregroundStyle(palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func beginSearch() {
        searchState = .loading
        searchRequest = SearchRequest(name: trimmedQuery)
    }

    private func search(_ request: SearchRequest) async {
        do {
            let results = try await library.searchArtistArtwork(name: request.name)
            guard !Task.isCancelled, searchRequest == request else { return }
            searchState = .loaded(results)
        } catch {
            guard !Task.isCancelled, searchRequest == request else { return }
            searchState = .failed
        }
    }

    private func edit(_ request: EditRequest) async {
        editError = nil
        defer { if !Task.isCancelled { editRequest = nil } }
        do {
            switch request {
            case .local(let url):
                let data = try await library.artistArtworkData(from: url)
                let image = try await decode(data)
                draft = Draft(data: data, image: image)
            case .online(let result, let index, let searchRequest):
                let data = try await library.artistArtworkData(from: result)
                let image = try await decode(data)
                draft = Draft(data: data, image: image, resultIndex: index, searchRequest: searchRequest)
            case .save:
                guard let draft else { return }
                try await library.saveArtistArtwork(id: artistID, data: draft.data)
                if !Task.isCancelled { dismiss() }
            }
        } catch {
            guard !Task.isCancelled else { return }
            switch request {
            case .local: editError = "artist_artwork.file_error"
            case .online: editError = "artist_artwork.image_error"
            case .save: editError = "artist_artwork.save_error"
            }
        }
    }

    private func decode(_ data: Data) async throws -> CGImage {
        let image = await LibraryCellArtwork.decode(data)
        try Task.checkCancellation()
        guard let image else { throw ArtistArtworkEditError.invalidImage }
        return image
    }

    private struct SearchRequest: Hashable {
        let id = UUID()
        let name: String
    }

    private enum SearchState {
        case idle, loading, loaded(ArtistArtworkSearch), failed
    }

    private enum EditRequest: Equatable {
        case local(URL), online(ArtistArtworkSearchResult, Int, SearchRequest), save
    }

    private struct Draft {
        let data: Data
        let image: CGImage
        var resultIndex: Int?
        var searchRequest: SearchRequest?
    }
}

private struct ArtistArtworkResultTile: View {
    @Environment(\.themePalette) private var palette
    @State private var visible = false
    @State private var thumbnail: CGImage?
    @State private var unavailable = false

    let result: ArtistArtworkSearchResult
    let library: LibraryService
    let placeholder: String
    let selected: Bool
    let canSelect: Bool
    let select: () -> Void

    private let size: CGFloat = 104

    private var candidateLabel: String {
        let candidate = result.candidate
        if let detail = candidate.disambiguation, !detail.isEmpty { return "\(candidate.artistName) (\(detail))" }
        return candidate.artistName
    }

    var body: some View {
        VStack(spacing: 4) {
            Button(action: select) {
                DetailArtworkTile(artwork: thumbnail, placeholder: placeholder, size: size)
                    .detailArtworkFrame(cornerRadius: 8, palette: palette)
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(palette.accent, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: candidateLabel))
            .accessibilityIdentifier("artistArtwork.result")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(Text(verbatim: candidateLabel))
            .disabled(!canSelect || thumbnail == nil)
            HStack(spacing: 4) {
                Text(verbatim: result.providerName).lineLimit(1)
                    .help(Text(verbatim: result.providerName))
                Link(destination: result.candidate.sourceURL) {
                    Image(systemName: "arrow.up.right.square")
                }
                .accessibilityLabel(Text("artist_artwork.source"))
                .help(Text("artist_artwork.source"))
            }
            if unavailable {
                Text("artist_artwork.image_error").multilineTextAlignment(.center)
            }
        }
        .frame(width: size)
        .font(.caption)
        .foregroundStyle(palette.muted)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: visible) {
            guard visible, thumbnail == nil, !unavailable else { return }
            do {
                let data = try await library.artistArtworkData(from: result)
                let image = await LibraryCellArtwork.decode(data, maxPixelSize: 208)
                guard !Task.isCancelled else { return }
                thumbnail = image
                unavailable = image == nil
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }
}
