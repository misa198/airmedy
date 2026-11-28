import Foundation

nonisolated struct NativePlaylistFiles: PlaylistFiles {
    @concurrent func readM3U8(_ url: URL) async throws -> M3U8Playlist {
        try Task.checkCancellation()
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let maximumBytes = 16 * 1024 * 1024
        let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        return try Self.parse(data)
    }

    @concurrent func writeM3U8(name: String, tracks: [Track], to url: URL) async throws {
        guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        guard url.pathExtension.lowercased() == "m3u8" else { throw CocoaError(.fileWriteInvalidFileName) }

        var contents = "#EXTM3U\n#EXTENC:UTF-8\n#PLAYLIST:\(Self.singleLine(name))\n"
        for track in tracks {
            try Task.checkCancellation()
            guard track.path.hasPrefix("/"), track.path.rangeOfCharacter(from: .newlines) == nil else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let artist = Self.singleLine(track.rawArtistNames)
            let title = Self.singleLine(track.title)
            contents += "#EXTINF:\(track.duration),\(artist.isEmpty ? title : "\(artist) - \(title)")\n"
            if !track.albumTitle.isEmpty { contents += "#EXTALB:\(Self.singleLine(track.albumTitle))\n" }
            if !artist.isEmpty { contents += "#EXTART:\(artist)\n" }
            if !track.rawGenreNames.isEmpty {
                let genre = track.rawGenreNames.prefix { $0 != ";" }
                contents += "#EXTGENRE:\(Self.singleLine(String(genre)))\n"
            }
            contents += track.path + "\n"
        }

        let data = Data(contents.utf8)
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    private static func singleLine(_ value: String) -> String {
        value.components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func parse(_ data: Data) throws -> M3U8Playlist {
        var playlist = M3U8Playlist()
        var entry = M3U8Playlist.Entry()
        var hasHeader = false
        for bytes in data.split(separator: 10) {
            try Task.checkCancellation()
            guard bytes.count < 64 * 1024,
                  let decoded = String(bytes: bytes, encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let line = decoded.last == "\r" ? String(decoded.dropLast()) : decoded
            guard !line.isEmpty else { continue }
            if !hasHeader {
                guard line == "#EXTM3U" || line == "\u{FEFF}#EXTM3U" else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                hasHeader = true
                continue
            }
            if line.hasPrefix("#PLAYLIST:") {
                playlist.name = String(line.dropFirst("#PLAYLIST:".count))
            } else if line.hasPrefix("#EXTART:") {
                entry.artist = String(line.dropFirst("#EXTART:".count))
            } else if line.hasPrefix("#EXTINF:"), let comma = line.firstIndex(of: ",") {
                let display = line[line.index(after: comma)...]
                if let separator = display.range(of: " - ") {
                    if entry.artist.isEmpty { entry.artist = String(display[..<separator.lowerBound]) }
                    if entry.title.isEmpty { entry.title = String(display[separator.upperBound...]) }
                } else if entry.title.isEmpty {
                    entry.title = String(display)
                }
            } else if !line.hasPrefix("#") {
                entry.path = line
                playlist.entries.append(entry)
                entry = .init()
            }
        }
        guard hasHeader else { throw CocoaError(.fileReadCorruptFile) }
        return playlist
    }
}
