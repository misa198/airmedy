import AppKit
import Observation

@MainActor
@Observable
final class MetadataEditModel {
    enum NumberField: String, CaseIterable {
        case trackNumber, totalTracks, discNumber, totalDiscs, bpm

        var keyPath: WritableKeyPath<MetadataUpdate, Int> {
            switch self {
            case .trackNumber: \.trackNumber
            case .totalTracks: \.totalTracks
            case .discNumber: \.discNumber
            case .totalDiscs: \.totalDiscs
            case .bpm: \.bpm
            }
        }
    }

    private let track: Track
    private let library: LibraryService
    var draft = MetadataUpdate()
    var numbers: [NumberField: String] = [:]
    private(set) var ready = false
    private(set) var loadFailed = false
    private(set) var saving = false
    private(set) var originalArtwork: Data?
    private(set) var preview: NSImage?
    var errorKey: String?
    var errorDetail: String?

    init(track: Track, library: LibraryService) {
        self.track = track
        self.library = library
    }

    func load() async {
        loadFailed = false
        errorKey = nil
        errorDetail = nil
        do {
            let metadata = try await library.metadataForEditing(id: track.id)
            let cached = try await library.originalArtwork(for: track.artworkKey)
            let artwork = metadata.artwork ?? cached
            var image: CGImage?
            if let artwork { image = await LibraryCellArtwork.decode(artwork) }
            try Task.checkCancellation()
            draft = MetadataUpdate(metadata)
            for field in NumberField.allCases { numbers[field] = String(draft[keyPath: field.keyPath]) }
            originalArtwork = artwork
            preview = image.map { NSImage(cgImage: $0, size: .zero) }
            ready = true
        } catch {
            guard !Task.isCancelled else { return }
            loadFailed = true
            errorKey = "metadata.load_failed"
            errorDetail = error.localizedDescription
        }
    }

    func chooseArtwork(_ url: URL) async {
        do {
            let data = try await library.readMetadataArtwork(url)
            let image = await LibraryCellArtwork.decode(data)
            try Task.checkCancellation()
            draft.artwork = data
            preview = image.map { NSImage(cgImage: $0, size: .zero) }
            errorKey = nil
            errorDetail = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorKey = "metadata.invalid_artwork"
            errorDetail = error.localizedDescription
        }
    }

    func exportArtwork(to url: URL) async {
        guard let originalArtwork else { return }
        do {
            try await library.exportMetadataArtwork(originalArtwork, to: url)
            errorKey = nil
            errorDetail = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorKey = "metadata.export_failed"
            errorDetail = error.localizedDescription
        }
    }

    func save() async -> Bool {
        guard ready, !saving else { return false }
        errorKey = nil
        errorDetail = nil
        saving = true
        defer { saving = false }
        do {
            var fields = draft
            for field in NumberField.allCases {
                let text = (numbers[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.isEmpty || text.utf8.allSatisfy({ (48...57).contains($0) }),
                      let value = text.isEmpty ? 0 : Int(text) else { throw MetadataEditError.invalidNumber }
                fields[keyPath: field.keyPath] = value
            }
            fields.releaseDate = fields.releaseDate.trimmingCharacters(in: .whitespacesAndNewlines)
            fields.originalDate = fields.originalDate.trimmingCharacters(in: .whitespacesAndNewlines)
            try fields.validate()
            try await library.saveMetadata(id: track.id, fields: fields)
            return true
        } catch let error as MetadataEditError {
            switch error {
            case .invalidDate: errorKey = "metadata.invalid_date"
            case .invalidNumber: errorKey = "metadata.invalid_number"
            default: errorKey = "metadata.write_failed"
            }
        } catch let failure as MetadataSaveFailure {
            switch failure.stage {
            case .write: errorKey = "metadata.write_failed"
            case .refresh: errorKey = "metadata.refresh_failed"
            case .playback: errorKey = "metadata.playback_failed"
            }
            errorDetail = [failure.detail, failure.recoveryDetail].compactMap { $0 }.joined(separator: "\n")
        } catch {
            errorKey = (error as? LibraryError) == .busy ? "library.error.busy" : "metadata.write_failed"
            errorDetail = error.localizedDescription
        }
        return false
    }
}
