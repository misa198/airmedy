import Foundation

// Opaque file-access data belongs to the application boundary, not the music domain.
nonisolated struct AccessibleFolder: Sendable, Equatable {
    let folder: WatchedFolder
    let bookmark: Data
    var id: String { folder.id }
    var path: String { folder.path }

    init(id: String, path: String, bookmark: Data) {
        folder = WatchedFolder(id: id, path: path)
        self.bookmark = bookmark
    }
}

nonisolated struct LibraryState: Sendable {
    var folders: [AccessibleFolder]
    var settings: LibrarySettings
    var count: Int
    var appliedSignature: String
    var metadataVersion: Int
}

nonisolated struct HomeOverview: Sendable {
    let recentlyPlayed: [Track]
    let mostListened: [Track]
    let leastListened: [Track]

    var isEmpty: Bool { leastListened.isEmpty }
}

nonisolated struct LibraryEntityDetails: Sendable {
    let name: String
    let albums: [Album]
    let tracks: [Track]
    let artworkKey: String?
}

nonisolated protocol LibraryRepository: Sendable {
    func state() async throws -> LibraryState
    func homeOverview() async throws -> HomeOverview
    func artistDetails(id: String) async throws -> LibraryEntityDetails?
    func genreDetails(id: String) async throws -> LibraryEntityDetails?
    func composerDetails(id: String) async throws -> LibraryEntityDetails?
    func allArtists() async throws -> [Artist]
    func allAlbums() async throws -> [Album]
    func album(id: String) async throws -> Album?
    func trackInfo(id: String) async throws -> Track?
    func trackID(path: String) async throws -> String?
    func allGenres() async throws -> [Genre]
    func allComposers() async throws -> [Composer]
    func saveSettings(_ settings: LibrarySettings) async throws
    func addFolder(_ folder: AccessibleFolder, replacing: [String]) async throws
    func updateBookmark(id: String, bookmark: Data) async throws
    func removeFolder(_ folder: WatchedFolder) async throws -> Set<String>
    func tracks(root: String?) async throws -> [MetadataRead]
    func persistMetadataEdit(_ value: TrackImport) async throws
    func persist(_ value: TrackImport) async throws
    func reconcile(root: String, found: Set<String>) async throws -> Set<String>
    func applySyncState(signature: String?, metadataVersion: Int?) async throws
    func setLocalArtwork(key: String, directory: String) async throws
    func artworkKeys() async throws -> Set<String>
    /// Atomically flips a track's favorite flag and returns the persisted state.
    func updateFavorite(id: String, setTo: Bool?) async throws -> Bool
    func searchDocumentCount() async throws -> Int
    /// Replaces every search document from current library and playlist rows in one transaction.
    /// User-owned rows are never modified; cancellation keeps the previous index.
    func rebuildSearchIndex() async throws
}

nonisolated struct ScanFile: Sendable {
    let path: String
    let size: Int64
    let mtime: Int64
}

nonisolated struct FolderScan: Sendable {
    var files: [ScanFile]
    var imageDirectories: [String]
}

nonisolated protocol LibraryFiles: Sendable {
    func select(_ url: URL) async throws -> AccessibleFolder
    func scan(_ folder: AccessibleFolder) async throws -> FolderScan
    func audioFile(at path: String, in folder: AccessibleFolder) async throws -> ScanFile
    func withAccess<T: Sendable>(_ folder: AccessibleFolder, operation: @Sendable () async throws -> T) async throws -> T
    func refreshedBookmark(_ folder: AccessibleFolder) async throws -> Data?
    func artistImage(directory: String) async throws -> Data?
}


nonisolated struct MetadataPlaybackSession: Sendable {
    var currentID: String?
    var generation: Int
    var state: PlaybackState
    var position: Double
}

nonisolated protocol MetadataPlayback: Sendable {
    func prepareMetadataEdit(trackID: String) async throws -> MetadataPlaybackSession
    func finishMetadataEdit(trackID: String, session: MetadataPlaybackSession) async throws
}

nonisolated struct MetadataSaveFailure: Error, Sendable {
    enum Stage: Sendable { case write, refresh, playback }
    var stage: Stage
    var detail: String
    var recoveryDetail: String?
}
