import Compression
import Foundation

/// Minimal ZIP reader for plugin archives: stored or deflated regular files, no encryption or
/// ZIP64. `pluginFiles` locates the plugin root and returns every file beneath it.
nonisolated enum LyricsPluginArchive {
    static let maxEntries = 256
    static let maxEntryBytes = 1 << 20
    static let maxTotalBytes = 8 << 20
    static let requiredFiles: Set<String> = ["plugin.json", "main.lua"]

    struct Entry {
        var name: String
        var data: Data
    }

    /// Files under the plugin root, keyed by relative path. The root is the archive root when it
    /// holds `plugin.json` and `main.lua`, else the single top-level folder that does (archivers
    /// often wrap content in one folder). Files outside that root and macOS metadata are ignored.
    static func pluginFiles(in archive: Data) throws -> [String: Data] {
        var files: [String: Data] = [:]
        var folded = Set<String>()
        for entry in try entries(in: archive) where !isMetadata(entry.name) {
            guard folded.insert(entry.name.lowercased()).inserted else {
                throw invalid("invalid, duplicate or oversized ZIP entry")
            }
            files[entry.name] = entry.data
        }
        let prefix: String
        if requiredFiles.isSubset(of: files.keys) {
            prefix = ""
        } else {
            let folders = Set(files.keys.compactMap { name in
                name.split(separator: "/").count == 2 ? String(name.split(separator: "/")[0]) : nil
            }).filter { folder in requiredFiles.allSatisfy { files["\(folder)/\($0)"] != nil } }
            guard folders.count == 1, let folder = folders.first else {
                throw invalid("ZIP must contain plugin.json and main.lua at its root or in one top-level folder")
            }
            prefix = folder + "/"
        }
        let plugin = Dictionary(uniqueKeysWithValues: files.compactMap { name, data in
            name.hasPrefix(prefix) ? (String(name.dropFirst(prefix.count)), data) : nil
        })
        // A path used as both a file and a folder cannot be published.
        for name in plugin.keys {
            var parent = name
            while let slash = parent.lastIndex(of: "/") {
                parent = String(parent[..<slash])
                guard plugin[parent] == nil else { throw invalid("ZIP path is both a file and a folder") }
            }
        }
        return plugin
    }

    private static func isMetadata(_ name: String) -> Bool {
        name.hasPrefix("__MACOSX/") || name == ".DS_Store" || name.hasSuffix("/.DS_Store")
    }

    /// Relative, normalized paths only: no absolute paths, backslashes, empty, `.` or `..` parts.
    private static func isSafePath(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("/") && !name.contains("\\") && !name.contains("\0")
            && name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Regular files in the archive; directory entries are skipped.
    static func entries(in archive: Data) throws -> [Entry] {
        let bytes = [UInt8](archive)
        guard let end = endOfCentralDirectory(bytes) else { throw invalid("read plugin ZIP: not a ZIP archive") }
        let count = Int(u16(bytes, end + 10))
        var offset = Int(u32(bytes, end + 16))
        guard u16(bytes, end + 4) == 0, u16(bytes, end + 6) == 0, count != 0xFFFF, offset != 0xFFFF_FFFF else {
            throw invalid("read plugin ZIP: multi-disk or ZIP64 archives are unsupported")
        }
        guard count <= maxEntries else { throw invalid("plugin ZIP has too many entries") }
        var entries: [Entry] = []
        var total = 0
        for _ in 0..<count {
            guard offset + 46 <= bytes.count, u32(bytes, offset) == 0x0201_4B50 else {
                throw invalid("read plugin ZIP: corrupt central directory")
            }
            let flags = u16(bytes, offset + 8)
            let method = u16(bytes, offset + 10)
            let crc = u32(bytes, offset + 16)
            let compressedSize = Int(u32(bytes, offset + 20))
            let size = Int(u32(bytes, offset + 24))
            let nameLength = Int(u16(bytes, offset + 28))
            let extraLength = Int(u16(bytes, offset + 30))
            let commentLength = Int(u16(bytes, offset + 32))
            let madeBy = u16(bytes, offset + 4) >> 8
            let external = u32(bytes, offset + 38)
            let localOffset = Int(u32(bytes, offset + 42))
            guard offset + 46 + nameLength <= bytes.count else { throw invalid("read plugin ZIP: corrupt entry name") }
            let name = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
            offset += 46 + nameLength + extraLength + commentLength

            // Unix mode in the high external-attribute bits; only regular files and folders are accepted.
            let mode = madeBy == 3 ? (external >> 16) & 0o170000 : 0
            let isDirectory = name.hasSuffix("/")
            guard isSafePath(isDirectory ? String(name.dropLast()) : name) else { throw invalid("unexpected ZIP path") }
            if isDirectory {
                guard size == 0, mode == 0 || mode == 0o040000 else { throw invalid("invalid ZIP folder entry") }
                continue
            }
            total += size
            guard flags & 0x1 == 0, mode == 0 || mode == 0o100000, size <= maxEntryBytes, total <= maxTotalBytes else {
                throw invalid("invalid, duplicate or oversized ZIP entry")
            }
            guard localOffset + 30 <= bytes.count, u32(bytes, localOffset) == 0x0403_4B50 else {
                throw invalid("read plugin ZIP: corrupt local header")
            }
            let start = localOffset + 30 + Int(u16(bytes, localOffset + 26)) + Int(u16(bytes, localOffset + 28))
            guard start + compressedSize <= bytes.count else { throw invalid("read plugin ZIP: truncated entry") }
            let stored = bytes[start..<(start + compressedSize)]
            let data: Data
            switch method {
            case 0:
                guard compressedSize == size else { throw invalid("read plugin ZIP: corrupt stored entry") }
                data = Data(stored)
            case 8:
                data = try inflate(Data(stored), size: size)
            default:
                throw invalid("read plugin ZIP: unsupported compression")
            }
            guard crc32(data) == crc else { throw invalid("read plugin ZIP: checksum mismatch") }
            entries.append(Entry(name: name, data: data))
        }
        return entries
    }

    private static func invalid(_ message: String) -> LyricsPluginError { LyricsPluginError(message) }

    private static func endOfCentralDirectory(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        for index in stride(from: bytes.count - 22, through: lowest, by: -1) where u32(bytes, index) == 0x0605_4B50 {
            return index
        }
        return nil
    }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        // One spare byte detects a stream longer than its declared size.
        var output = Data(count: size + 1)
        let written = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw invalid("read plugin ZIP: corrupt deflated entry") }
        return output.prefix(size)
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        (0..<8).reduce(UInt32(value)) { crc, _ in crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(UInt32.max) { crcTable[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
