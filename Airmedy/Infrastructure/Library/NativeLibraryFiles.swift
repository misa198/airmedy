import Foundation

actor NativeLibraryFiles: LibraryFiles {
    static let extensions: Set<String> = ["mp3", "flac", "m4a", "wav", "ogg", "opus", "aiff", "aif", "ape", "wv", "dsf", "dff"]

    func select(_ url: URL) throws -> AccessibleFolder {
        guard url.isFileURL, !url.path.contains("\0") else { throw LibraryError.unavailableFolder }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let folder = url.standardizedFileURL.resolvingSymlinksInPath()
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw LibraryError.unavailableFolder
        }
        let data = try folder.bookmarkData(options: [.withSecurityScope],
                                           includingResourceValuesForKeys: nil, relativeTo: nil)
        return AccessibleFolder(id: UUID().uuidString.lowercased(), path: folder.path, bookmark: data)
    }

    private func resolve(_ folder: AccessibleFolder) throws -> (URL, Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: folder.bookmark, options: [.withSecurityScope, .withoutUI],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        // A moved root needs explicit selection; never silently change path-derived track IDs.
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == folder.path else {
            throw LibraryError.unavailableFolder
        }
        return (url, stale)
    }

    func refreshedBookmark(_ folder: AccessibleFolder) throws -> Data? {
        let (url, stale) = try resolve(folder)
        guard stale else { return nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: [.withSecurityScope],
                                    includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func withAccess<T: Sendable>(_ folder: AccessibleFolder, operation: @Sendable () async throws -> T) async throws -> T {
        let (url, _) = try resolve(folder)
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw LibraryError.unavailableFolder
        }
        return try await operation()
    }

    func audioFile(at path: String, in folder: AccessibleFolder) throws -> ScanFile {
        guard path.hasPrefix("/"), !path.contains("\0"),
              LibraryPolicy.contains(root: folder.path, path: path) else {
            throw LibraryError.invalidMetadata
        }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == path,
              Self.extensions.contains(url.pathExtension.lowercased()) else {
            throw LibraryError.invalidMetadata
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isReadableKey, .fileSizeKey, .contentModificationDateKey]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isRegularFile == true, values.isReadable == true,
              let size = values.fileSize, let modified = values.contentModificationDate else {
            throw LibraryError.invalidMetadata
        }
        return ScanFile(path: path, size: Int64(size), mtime: Int64(modified.timeIntervalSince1970))
    }

    func scan(_ folder: AccessibleFolder) throws -> FolderScan {
        let root = URL(fileURLWithPath: folder.path, isDirectory: true)
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw LibraryError.unavailableFolder
        }
        var failure: Error?
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: .producesRelativePathURLs, errorHandler: { _, error in
            failure = error
            return false
        }) else { throw LibraryError.unavailableFolder }
        var result = FolderScan(files: [], imageDirectories: [])
        var imageDirs = Set<String>()
        for case let url as URL in walker {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: Set(keys))
            // No symlink escape from the selected root; directories are never followed.
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true { continue }
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            guard values.isRegularFile == true else { continue }
            // The enumerator can use another spelling of the bookmarked root, such as /private/var for /var.
            let path = (folder.path as NSString).appendingPathComponent(url.relativePath)
            if ["artist.jpg", "artist.jpeg", "artist.png"].contains(name.lowercased()) {
                imageDirs.insert((path as NSString).deletingLastPathComponent)
            }
            if Self.extensions.contains(url.pathExtension.lowercased()) {
                guard let size = values.fileSize, let modified = values.contentModificationDate else { throw LibraryError.unavailableFolder }
                result.files.append(ScanFile(path: path, size: Int64(size), mtime: Int64(modified.timeIntervalSince1970)))
            }
        }
        if let failure { throw failure }
        result.imageDirectories = imageDirs.sorted()
        return result
    }

    func artistImage(directory: String) throws -> Data? {
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .fileSizeKey])
        for name in ["artist.jpg", "artist.jpeg", "artist.png"] {
            if let url = entries.first(where: { $0.lastPathComponent.lowercased() == name }) {
                let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
                guard values.isSymbolicLink != true, let size = values.fileSize, size <= 32 * 1024 * 1024 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return try Data(contentsOf: url)
            }
        }
        return nil
    }
}
