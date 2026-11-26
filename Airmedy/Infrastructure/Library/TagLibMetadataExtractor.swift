import Foundation
import NativeTagLib

nonisolated struct TagLibMetadataExtractor: MetadataExtractor {
    @concurrent func extract(_ file: ScanFile) async throws -> MetadataRead {
        try Task.checkCancellation()
        guard !file.path.contains("\0"), let handle = taglib_file_new(file.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { taglib_file_free(handle) }
        guard taglib_file_is_valid(handle) != 0, let properties = taglib_file_audioproperties(handle) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var tags: [String: [String]] = [:]
        if let keys = taglib_property_keys(handle) {
            defer { taglib_property_free(keys) }
            var index = 0
            while let key = keys[index] {
                let name = String(cString: key)
                if let values = taglib_property_get(handle, key) {
                    defer { taglib_property_free(values) }
                    var list: [String] = []
                    var offset = 0
                    while let value = values[offset] {
                        list.append(String(cString: value))
                        offset += 1
                    }
                    tags[name] = list
                }
                index += 1
            }
        }
        func first(_ keys: String...) -> String {
            for key in keys { if let value = tags[key]?.first, !value.isEmpty { return value } }
            return ""
        }
        func all(_ keys: String...) -> String {
            var seen = Set<String>()
            return keys.flatMap { tags[$0] ?? [] }.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "; ")
        }
        func number(_ string: String) -> Int { Int(string) ?? 0 }
        var track = Track()
        track.path = file.path
        track.fileSize = file.size
        track.mtime = file.mtime
        track.format = URL(fileURLWithPath: file.path).pathExtension
        track.title = first("TITLE")
        track.sortTitle = first("TITLESORT", "TSOT", "sonm")
        if track.sortTitle.isEmpty { track.sortTitle = LibraryPolicy.sort(track.title) }
        track.rawArtistNames = all("ARTIST", "TPE1", "©ART")
        track.rawAlbumArtistNames = all("ALBUMARTIST", "ALBUM ARTIST", "TPE2", "aART", "BAND")
        track.rawGenreNames = all("GENRE", "TCON", "©gen")
        track.rawComposerNames = all("COMPOSER", "TCOM", "©wrt")
        track.copyright = first("COPYRIGHT", "TCOP", "cprt", "©cpr")
        track.bpm = number(first("BPM", "TBPM", "tmpo"))
        track.label = first("LABEL", "PUBLISHER", "TPUB", "pub ")
        track.isrc = first("ISRC", "TSRC")
        (track.releaseDate, track.originalDate) = Self.dates(from: tags)
        let trackParts = first("TRACKNUMBER", "TRACK").components(separatedBy: "/")
        let discParts = first("DISCNUMBER", "DISC").components(separatedBy: "/")
        track.trackNumber = number(trackParts[0])
        track.discNumber = number(discParts[0])
        let totalTracks = first("TRACKTOTAL", "TOTALTRACKS")
        let totalDiscs = first("DISCTOTAL", "TOTALDISCS")
        track.totalTracks = number(totalTracks.isEmpty && trackParts.count == 2 ? trackParts[1] : totalTracks)
        track.totalDiscs = number(totalDiscs.isEmpty && discParts.count == 2 ? discParts[1] : totalDiscs)
        track.duration = Int(taglib_audioproperties_length(properties))
        track.bitrate = Int(taglib_audioproperties_bitrate(properties))
        track.sampleRate = Int(taglib_audioproperties_samplerate(properties))
        guard track.sampleRate > 0 else { throw CocoaError(.fileReadCorruptFile) }
        track.bitDepth = Int(airmedy_bit_depth(properties))
        track.codec = String(cString: airmedy_codec(properties))
        track.otherMetadata = String(decoding: try JSONEncoder().encode(tags), as: UTF8.self)
        var album = Album()
        album.title = first("ALBUM")
        album.sortTitle = first("ALBUMSORT", "TSOA", "soal")
        if album.sortTitle.isEmpty { album.sortTitle = LibraryPolicy.sort(album.title) }
        album.releaseDate = track.releaseDate
        album.originalDate = track.originalDate
        album.copyright = track.copyright
        var artwork: Data?
        if let pictures = taglib_complex_property_get(handle, "PICTURE") {
            defer { taglib_complex_property_free(pictures) }
            if pictures[0] != nil {
                var image = TagLib_Complex_Property_Picture_Data()
                taglib_picture_from_complex_property(pictures, &image)
                if image.size > 0, image.size <= 32 * 1024 * 1024, let bytes = image.data {
                    artwork = Data(bytes: bytes, count: Int(image.size))
                }
            }
        }
        try Task.checkCancellation()
        // Don't persist a stamp for bytes changed while extraction was in flight.
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard (attributes[.size] as? NSNumber)?.int64Value == file.size,
              (attributes[.modificationDate] as? Date).map({ Int64($0.timeIntervalSince1970) }) == file.mtime else {
            throw CocoaError(.fileReadUnknown)
        }
        return MetadataRead(track: track, album: album, artwork: artwork, lyrics: first("LYRICS"))
    }

    static func dates(from tags: [String: [String]]) -> (release: String, original: String) {
        func date(_ keys: String...) -> String? {
            for key in keys {
                for value in tags[key] ?? [] {
                    if let parsed = PartialMetadataDate.parse(value) { return parsed }
                }
            }
            return nil
        }

        let release = date("TDRL", "RELEASEDATE", "TDRC", "DATE", "TYER", "YEAR") ?? ""
        let original = date("TDOR", "ORIGINALDATE", "TORY") ?? release
        return (release, original)
    }

}
