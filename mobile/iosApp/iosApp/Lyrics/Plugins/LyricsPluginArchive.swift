import Compression
import Foundation

/// Minimal ZIP reader for plugin archives with the checks of Android's `readPluginArchive`:
/// stored or deflated regular files located through the central directory, no encryption, ZIP64
/// or multi-disk archives, bounded sizes, matching local headers and verified checksums.
enum LyricsPluginArchive {
    static let maxArchiveBytes = 2 << 20
    static let maxEntries = 256
    static let maxEntryBytes = LuaPluginRuntime.maxLyricBytes
    static let maxTotalBytes = 8 << 20
    static let fileLimits = [LyricsPluginManifest.fileName: LyricsPluginManifest.maxBytes,
                             LyricsPluginManifest.scriptName: LuaPluginRuntime.maxScriptBytes]

    /// Files under the plugin root, keyed by relative path. The root is the archive root when it
    /// holds `plugin.json` and `main.lua`, else the single top-level folder that does (archivers
    /// often wrap content in one folder). Files outside that root and macOS metadata are ignored.
    static func pluginFiles(in archive: Data) throws -> [String: Data] {
        let bytes = [UInt8](archive)
        guard (22...maxArchiveBytes).contains(bytes.count) else { throw invalid("Invalid plugin ZIP size") }
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        guard let end = stride(from: bytes.count - 22, through: lowest, by: -1).first(where: {
            u32(bytes, $0) == 0x0605_4B50 && $0 + 22 + Int(u16(bytes, $0 + 20)) == bytes.count
        }) else { throw invalid("Invalid plugin ZIP directory") }
        let count = Int(u16(bytes, end + 10))
        guard u16(bytes, end + 4) == 0, u16(bytes, end + 6) == 0, Int(u16(bytes, end + 8)) == count,
              (1...maxEntries).contains(count) else {
            throw invalid("Unsupported plugin ZIP directory")
        }
        let centralStart = Int(u32(bytes, end + 16))
        guard centralStart <= end, Int(u32(bytes, end + 12)) == end - centralStart else {
            throw invalid("Invalid ZIP directory size")
        }

        var offset = centralStart
        var files: [String: Data] = [:]
        var folded = Set<String>()
        var total = 0
        for _ in 0..<count {
            guard offset <= end - 46, u32(bytes, offset) == 0x0201_4B50 else { throw invalid("Invalid ZIP entry") }
            let nameLength = Int(u16(bytes, offset + 28))
            let next = offset + 46 + nameLength + Int(u16(bytes, offset + 30)) + Int(u16(bytes, offset + 32))
            guard next <= end else { throw invalid("Truncated ZIP entry") }
            guard let name = String(strictUTF8: bytes[(offset + 46)..<(offset + 46 + nameLength)]) else {
                throw invalid("Invalid ZIP entry")
            }
            let isFolder = name.hasSuffix("/")
            guard isSafePath(isFolder ? String(name.dropLast()) : name) else { throw invalid("Unexpected ZIP path") }
            let attributes = u32(bytes, offset + 38)
            let mode = u16(bytes, offset + 4) >> 8 == 3 ? (attributes >> 16) & 0xF000 : 0
            let size = Int(u32(bytes, offset + 24))
            let compressedSize = Int(u32(bytes, offset + 20))
            let local = Int(u32(bytes, offset + 42))
            guard u16(bytes, offset + 8) & 1 == 0, u16(bytes, offset + 34) == 0, compressedSize <= bytes.count else {
                throw invalid("Unsupported ZIP entry")
            }
            if isFolder {
                guard size == 0, mode == 0 || mode == 0x4000 else { throw invalid("Invalid ZIP folder entry") }
            } else {
                let method = u16(bytes, offset + 10)
                let crc = u32(bytes, offset + 16)
                total += size
                guard mode == 0 || mode == 0x8000, attributes & 0x10 == 0, size <= maxEntryBytes, total <= maxTotalBytes else {
                    throw invalid("Invalid or oversized ZIP entry")
                }
                guard local <= centralStart - 30, u32(bytes, local) == 0x0403_4B50, u16(bytes, local + 6) & 1 == 0,
                      u16(bytes, local + 8) == method else {
                    throw invalid("Invalid ZIP local header")
                }
                let nameStart = local + 30
                let nameEnd = nameStart + Int(u16(bytes, local + 26))
                let start = nameEnd + Int(u16(bytes, local + 28))
                guard start <= centralStart - compressedSize, nameEnd <= bytes.count,
                      String(strictUTF8: bytes[nameStart..<nameEnd]) == name else {
                    throw invalid("ZIP entry disagrees with its directory")
                }
                let data: Data
                switch method {
                case 0:
                    guard compressedSize == size else { throw invalid("Invalid stored ZIP entry size") }
                    data = Data(bytes[start..<(start + size)])
                case 8:
                    data = try inflate(Data(bytes[start..<(start + compressedSize)]), size: size)
                default:
                    throw invalid("Unsupported ZIP compression")
                }
                guard crc32(data) == crc else { throw invalid("ZIP checksum mismatch") }
                if !name.hasPrefix("__MACOSX/"), name != ".DS_Store", !name.hasSuffix("/.DS_Store") {
                    guard folded.insert(name.lowercased()).inserted else { throw invalid("Duplicate ZIP entry") }
                    files[name] = data
                }
            }
            offset = next
        }
        guard offset == end else { throw invalid("Invalid ZIP directory") }

        let required = Set(fileLimits.keys)
        let prefix: String
        if required.isSubset(of: files.keys) {
            prefix = ""
        } else {
            let folders = Set(files.keys.compactMap { name -> String? in
                let parts = name.split(separator: "/", omittingEmptySubsequences: false)
                return parts.count == 2 ? String(parts[0]) : nil
            }).filter { folder in required.allSatisfy { files["\(folder)/\($0)"] != nil } }
            guard folders.count == 1, let folder = folders.first else {
                throw invalid("ZIP must contain plugin.json and main.lua at its root or in one top-level folder")
            }
            prefix = folder + "/"
        }
        let plugin = Dictionary(uniqueKeysWithValues: files.compactMap { name, data in
            name.hasPrefix(prefix) ? (String(name.dropFirst(prefix.count)), data) : nil
        })
        for (name, limit) in fileLimits where plugin[name]!.count > limit {
            throw invalid("Oversized plugin file \(name)")
        }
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

    /// Relative, normalized paths only: no absolute paths, backslashes, empty, `.` or `..` parts.
    private static func isSafePath(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("/") && !name.contains(where: { $0 == "\\" || $0 == "\0" })
            && name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func invalid(_ message: String) -> LyricsPluginError { LyricsPluginError(message) }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        // One spare byte detects a stream longer than its declared size.
        var output = Data(count: size + 1)
        let written = data.isEmpty ? 0 : output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size, size > 0 || !data.isEmpty else { throw invalid("Invalid deflated ZIP entry") }
        return output.prefix(size)
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        (0..<8).reduce(UInt32(value)) { crc, _ in crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(UInt32.max) { crcTable[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}

private extension String {
    /// Strict UTF-8 decoding, as Android's `decodeToString(throwOnInvalidSequence = true)`.
    init?(strictUTF8 bytes: ArraySlice<UInt8>) {
        guard let value = String(bytes: bytes, encoding: .utf8) else { return nil }
        self = value
    }
}
