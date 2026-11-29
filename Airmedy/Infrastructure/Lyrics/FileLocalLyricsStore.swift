import Foundation

actor FileLocalLyricsStore: LocalLyricsFiles {
    private let files: any LibraryFiles

    init(files: any LibraryFiles) { self.files = files }

    func writeSidecar(_ result: LyricsSearchResult, path: String, libraryFolder: AccessibleFolder) async throws {
        try Task.checkCancellation()
        try LyricsPolicy.validate(content: result.content)
        guard path.hasPrefix("/"), !path.contains("\0"), LibraryPolicy.contains(root: libraryFolder.path, path: path) else {
            throw LibraryError.unavailableFolder
        }
        try await files.withAccess(libraryFolder) {
            try await self.write(result, audio: URL(fileURLWithPath: path), root: libraryFolder.path)
        }
    }

    private func write(_ result: LyricsSearchResult, audio: URL, root: String) throws {
        try Task.checkCancellation()
        let directory = audio.deletingLastPathComponent().resolvingSymlinksInPath()
        guard LibraryPolicy.contains(root: root, path: directory.path) else { throw LibraryError.unavailableFolder }
        let values = try audio.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else { throw LibraryError.unavailableFolder }

        let suffix = result.format.sidecarExtension
        let name = audio.deletingPathExtension().lastPathComponent
        let destination = directory.appendingPathComponent(name).appendingPathExtension(suffix)
        let manager = FileManager.default
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: staging) }
        let file = staging.appendingPathComponent(destination.lastPathComponent)
        try Data(result.content.utf8).write(to: file)
        try Task.checkCancellation()
        // Link the complete file only if the destination is still free.
        try manager.linkItem(at: file, to: destination)
    }

    func read(path: String, libraryFolder: AccessibleFolder?, settings: LocalLyricsSettings,
              formats: [LyricsFormat], includeMacOnlyFormats: Bool = true) async throws -> Lyric? {
        try Task.checkCancellation()
        let candidates = LyricsPluginPreferences.completing(formats).filter {
            includeMacOnlyFormats || $0.mobileFormat != nil
        }
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let audio = URL(fileURLWithPath: path)
        let directory = audio.deletingLastPathComponent()
        let basename = audio.deletingPathExtension().lastPathComponent

        if let libraryFolder, LibraryPolicy.contains(root: libraryFolder.path, path: path) {
            let local = try? await files.withAccess(libraryFolder) {
                await self.besideTrack(directory: directory, basename: basename, root: libraryFolder.path,
                                       settings: settings, candidates: candidates)
            }
            try Task.checkCancellation()
            if let local { return local }
        }
        if settings.folderEnabled, let folder = settings.folder {
            let local = try? await files.withAccess(folder) {
                await self.readDirectory(URL(fileURLWithPath: folder.path, isDirectory: true), basename: basename,
                                         candidates: candidates)
            }
            try Task.checkCancellation()
            return local
        }
        return nil
    }

    private func besideTrack(directory: URL, basename: String, root: String, settings: LocalLyricsSettings,
                             candidates: [LyricsFormat]) -> Lyric? {
        let resolved = directory.resolvingSymlinksInPath().path
        guard LibraryPolicy.contains(root: root, path: resolved) else { return nil }
        if let lyric = readDirectory(directory, basename: basename, candidates: candidates) { return lyric }
        guard settings.subfolderEnabled, LocalLyricsSettings.validSubfolder(settings.subfolderName) else { return nil }
        let exact = directory.appendingPathComponent(settings.subfolderName, isDirectory: true)
        if isDirectory(exact) { return readDirectory(exact, basename: basename, candidates: candidates) }
        let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let matching = entries?.sorted { $0.lastPathComponent < $1.lastPathComponent }.first {
            $0.lastPathComponent.caseInsensitiveCompare(settings.subfolderName) == .orderedSame && isDirectory($0)
        }
        return matching.flatMap { readDirectory($0, basename: basename, candidates: candidates) }
    }

    private func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink == false
    }

    /// Same-basename files in one location, ranked by the user's format order.
    private func readDirectory(_ directory: URL, basename: String, candidates: [LyricsFormat]) -> Lyric? {
        for format in candidates {
            let ext = format.sidecarExtension
            if Task.isCancelled { return nil }
            let url = directory.appendingPathComponent(basename).appendingPathExtension(ext)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let size = values.fileSize, size > 0, size <= LyricsPolicy.maxLyricBytes,
                  let file = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? file.close() }
            guard let bytes = try? file.read(upToCount: LyricsPolicy.maxLyricBytes + 1),
                  bytes.count <= LyricsPolicy.maxLyricBytes else { continue }
            var content = String(decoding: bytes, as: UTF8.self)
            if content.hasPrefix("\u{FEFF}") { content.removeFirst() }
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            return Lyric(content: content, source: "local-\(ext)", format: format)
        }
        return nil
    }

}
