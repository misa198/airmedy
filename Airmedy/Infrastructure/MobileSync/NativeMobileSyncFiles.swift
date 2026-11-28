import CryptoKit
import Foundation

/// Read-only library and artwork file access for mobile sync. Audio stays inside its
/// watched folder; reads hold a descriptor opened under the folder's security scope.
nonisolated struct NativeMobileSyncFiles: MobileSyncFiles {
    private static let chunk = 256 << 10
    private let files: any LibraryFiles
    private let artwork: any ArtworkCache
    private let artworkDirectory: URL

    init(files: any LibraryFiles, artwork: any ArtworkCache, artworkDirectory: URL) {
        self.files = files
        self.artwork = artwork
        self.artworkDirectory = artworkDirectory
    }

    func stamp(path: String, folder: AccessibleFolder?) async throws -> SyncFileStamp {
        try await access(path: path, folder: folder) {
            let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey,
                                                                                .contentModificationDateKey])
            guard values.isRegularFile == true, let size = values.fileSize else { throw CocoaError(.fileReadNoSuchFile) }
            let modified = Int64(((values.contentModificationDate ?? .distantPast).timeIntervalSince1970 * 1_000_000).rounded())
            return SyncFileStamp(size: Int64(size), modified: modified)
        }
    }

    func digest(path: String, folder: AccessibleFolder?) async throws -> SyncFileDigest {
        try await access(path: path, folder: folder) { try Self.hash(path) }
    }

    func open(path: String, folder: AccessibleFolder?) async throws -> any SyncAssetReader {
        try await access(path: path, folder: folder) {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            do {
                let size = try handle.seekToEnd()
                try handle.seek(toOffset: 0)
                return FileAssetReader(handle: handle, size: Int64(size))
            } catch {
                try? handle.close()
                throw error
            }
        }
    }

    func artworkPath(_ key: String) -> String? {
        // Keys are content hashes plus an image suffix; never resolve a path component.
        guard key.wholeMatch(of: #/[0-9a-f]{64}\.(?:jpg|png|webp)/#) != nil else { return nil }
        let url = artworkDirectory.appendingPathComponent(key)
        return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    func saveArtwork(_ data: Data) async throws -> String { try await artwork.save(data) }

    @concurrent private func access<T: Sendable>(path: String, folder: AccessibleFolder?,
                                                 _ operation: @escaping @Sendable () throws -> T) async throws -> T {
        guard path.hasPrefix("/"), !path.contains("\0") else { throw CocoaError(.fileReadInvalidFileName) }
        guard let folder else { return try operation() }
        guard LibraryPolicy.contains(root: folder.path, path: path) else { throw LibraryError.unavailableFolder }
        return try await files.withAccess(folder) { try operation() }
    }

    private static func hash(_ path: String) throws -> SyncFileDigest {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let data = try handle.read(upToCount: chunk), !data.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: data)
            size += Int64(data.count)
        }
        return SyncFileDigest(sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(), size: size)
    }
}

/// One open descriptor read sequentially by the HTTP server.
private actor FileAssetReader: SyncAssetReader {
    nonisolated let size: Int64
    private var handle: FileHandle?

    init(handle: FileHandle, size: Int64) {
        self.handle = handle
        self.size = size
    }

    func read(upTo count: Int) throws -> Data {
        guard let handle else { return Data() }
        return try handle.read(upToCount: count) ?? Data()
    }

    func close() {
        try? handle?.close()
        handle = nil
    }
}
