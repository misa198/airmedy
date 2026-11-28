import Foundation
import NativeTagLib

nonisolated struct TagLibMetadataWriter: MetadataWriter {
    @concurrent func read(path: String) async throws -> MetadataRead {
        guard URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path == path else {
            throw LibraryError.unavailableFolder
        }
        return try await TagLibMetadataExtractor().extract(Self.stamp(path))
    }

    @concurrent func write(path: String, fields: MetadataUpdate) async throws {
        try fields.validate()
        try Task.checkCancellation()
        let url = URL(fileURLWithPath: path)
        let manager = FileManager.default
        guard path.hasPrefix("/"), !path.contains("\0"),
              url.standardizedFileURL.resolvingSymlinksInPath().path == path,
              try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
              manager.isWritableFile(atPath: path) else { throw CocoaError(.fileWriteNoPermission) }
        let original = try manager.attributesOfItem(atPath: path)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".airmedy-metadata-" + UUID().uuidString)
            .appendingPathExtension(url.pathExtension)
        defer { try? manager.removeItem(at: temporary) }
        try manager.copyItem(at: url, to: temporary)
        let before = try await read(path: temporary.path)
        try Self.writeTags(path: temporary.path, fields: fields)
        let after = try await read(path: temporary.path)
        // Refuse formats that silently discard edited fields before replacing user bytes.
        var expected = fields
        expected.artwork = nil
        var actual = MetadataUpdate(after)
        if expected.originalDate.isEmpty { expected.originalDate = expected.releaseDate }
        actual.artwork = nil
        guard actual == expected,
              before.track.duration == after.track.duration,
              before.track.sampleRate == after.track.sampleRate,
              before.track.copyright == after.track.copyright,
              fields.artwork == nil ? before.artwork == after.artwork : fields.artwork == after.artwork else {
            throw MetadataEditError.unsupportedWrite
        }
        let current = try manager.attributesOfItem(atPath: path)
        for key in [FileAttributeKey.size, .modificationDate, .systemFileNumber] {
            guard (original[key] as? NSObject) == (current[key] as? NSObject) else { throw MetadataEditError.fileChanged }
        }
        try Task.checkCancellation()
        _ = try manager.replaceItemAt(url, withItemAt: temporary)
    }

    private static func stamp(_ path: String) throws -> ScanFile {
        guard path.hasPrefix("/"), !path.contains("\0") else { throw LibraryError.invalidMetadata }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard let size = attributes[.size] as? NSNumber, let date = attributes[.modificationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        return ScanFile(path: path, size: size.int64Value, mtime: Int64(date.timeIntervalSince1970))
    }

    private static func writeTags(path: String, fields: MetadataUpdate) throws {
        guard let handle = taglib_file_new(path) else { throw CocoaError(.fileReadCorruptFile) }
        defer { taglib_file_free(handle) }
        guard taglib_file_is_valid(handle) != 0 else { throw CocoaError(.fileReadCorruptFile) }
        // Remove aliases read ahead of our canonical values, including obsolete year tags.
        for key in ["TDRL", "TDRC", "TYER", "YEAR", "TDOR", "TORY", "TPE1", "©ART",
                    "ALBUM ARTIST", "TPE2", "aART", "BAND", "TCON", "©gen", "TCOM", "©wrt",
                    "TRACK", "DISC", "TRACKTOTAL", "TOTALTRACKS", "DISCTOTAL", "TOTALDISCS",
                    "TBPM", "tmpo", "PUBLISHER", "TPUB", "pub ", "TSRC"] {
            taglib_property_set(handle, key, nil)
        }
        let values = [
            "TITLE": fields.title, "ARTIST": fields.artist, "ALBUMARTIST": fields.albumArtist,
            "ALBUM": fields.albumTitle, "GENRE": fields.genre, "COMPOSER": fields.composer,
            "DATE": fields.releaseDate, "RELEASEDATE": fields.releaseDate, "ORIGINALDATE": fields.originalDate,
            "TRACKNUMBER": "\(fields.trackNumber)/\(fields.totalTracks)",
            "DISCNUMBER": "\(fields.discNumber)/\(fields.totalDiscs)",
            "BPM": String(fields.bpm), "LABEL": fields.label, "ISRC": fields.isrc, "LYRICS": fields.lyrics
        ]
        for (key, value) in values {
            if value.isEmpty { taglib_property_set(handle, key, nil) }
            else { taglib_property_set(handle, key, value) }
        }
        if let data = fields.artwork {
            let mime = try NativeMetadataArtworkFiles.mime(data)
            let saved = data.withUnsafeBytes { bytes in
                airmedy_set_picture(handle, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), UInt32(data.count), mime)
            }
            guard saved != 0 else { throw MetadataEditError.unsupportedWrite }
        }
        guard taglib_file_save(handle) != 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
