import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Content-addressed artwork store. Originals are `{sha256}.{jpg|png|webp}`;
/// resized JPEG variants are `{sha256}_sm.jpg` (64 px) and `{sha256}_md.jpg`
/// (500 px), matching the desktop cache layout.
actor DiskArtworkCache: ArtworkCache, PlaylistCoverFiles, ArtistArtworkCache {
    private static let maxBytes = 32 * 1024 * 1024
    private let directory: URL
    private var pendingRegistrations = 0
    private var registrationRevision = 0
    init(directory: URL) { self.directory = directory }

    func importCover(_ url: URL, register: @Sendable (String) async throws -> Void) async throws {
        try Task.checkCancellation()
        let data = try Self.readCover(url)
        let key = try save(data)
        try await registerArtwork(key, register: register)
    }

    func registerArtistArtwork(_ data: Data, register: @Sendable (String) async throws -> Void) async throws -> Bool {
        let key: String
        do {
            key = try save(data)
        } catch let error as CocoaError where error.code == .fileReadCorruptFile {
            return false
        }
        try await registerArtwork(key, register: register)
        return true
    }

    func validateArtistArtwork(_ data: Data) throws {
        try Task.checkCancellation()
        _ = try Self.validatedSource(data)
    }

    private func registerArtwork(_ key: String, register: @Sendable (String) async throws -> Void) async throws {
        pendingRegistrations += 1
        registrationRevision += 1
        defer { pendingRegistrations -= 1 }
        try Task.checkCancellation()
        try await register(key)
    }

    private static func readCover(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, (1...maxBytes).contains(size) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              type == UTType.jpeg.identifier || type == UTType.png.identifier else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    func save(_ data: Data) throws -> String {
        try Task.checkCancellation()
        let (source, suffix) = try Self.validatedSource(data)
        guard let small = Self.resized(source, size: .small) else { throw CocoaError(.fileReadCorruptFile) }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(hash + suffix)
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
        // Variants are best-effort like the desktop: a failed write is backfilled on read.
        for size in ArtworkSize.allCases {
            try Task.checkCancellation()
            let variant = variantURL(hash: hash, size: size)
            guard !FileManager.default.fileExists(atPath: variant.path),
                  let image = size == .small ? small : Self.resized(source, size: size),
                  let jpeg = Self.jpeg(image) else { continue }
            try? jpeg.write(to: variant, options: .atomic)
        }
        return hash + suffix
    }

    private static func validatedSource(_ data: Data) throws -> (CGImageSource, String) {
        guard !data.isEmpty, data.count <= Self.maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 32768, height <= 32768 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let suffix: String
        switch type as String {
        case UTType.png.identifier: suffix = ".png"
        case UTType.jpeg.identifier: suffix = ".jpg"
        case UTType.webP.identifier: suffix = ".webp"
        default: throw CocoaError(.fileReadCorruptFile)
        }
        return (source, suffix)
    }

    func original(for key: String) throws -> Data? {
        try Task.checkCancellation()
        guard Self.hash(ofKey: key) != nil else { return nil }
        return Self.read(directory.appendingPathComponent(key))
    }

    func artwork(for key: String, size: ArtworkSize) throws -> Data? {
        try Task.checkCancellation()
        guard let hash = Self.hash(ofKey: key) else { return nil }
        let variant = variantURL(hash: hash, size: size)
        if let data = Self.read(variant) { return data }
        // Artwork saved before variants existed: regenerate from the original.
        guard let original = Self.read(directory.appendingPathComponent(key)),
              let source = CGImageSourceCreateWithData(original as CFData, nil),
              let image = Self.resized(source, size: size),
              let jpeg = Self.jpeg(image) else { return nil }
        try Task.checkCancellation()
        try? jpeg.write(to: variant, options: .atomic)
        return jpeg
    }

    func cleanup(activeKeys: @Sendable () async throws -> Set<String>) async throws {
        // The database snapshot must include every artwork file saved before this sweep.
        guard pendingRegistrations == 0 else { return }
        let revision = registrationRevision
        let keys = try await activeKeys()
        guard revision == registrationRevision else { return }
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let activeHashes = Set(keys.compactMap(Self.hash(ofKey:)))
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            let keep = Self.hash(ofVariant: name).map(activeHashes.contains) ?? keys.contains(name)
            if !keep { try FileManager.default.removeItem(at: url) }
        }
    }

    private func variantURL(hash: String, size: ArtworkSize) -> URL {
        directory.appendingPathComponent("\(hash)_\(size.rawValue).jpg")
    }

    private static func isHash(_ value: Substring) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Hash of a valid original key (`{hash}.{jpg|png|webp}`), nil for anything else.
    private static func hash(ofKey key: String) -> String? {
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, isHash(parts[0]), ["jpg", "png", "webp"].contains(parts[1]) else { return nil }
        return String(parts[0])
    }

    /// Hash of a variant file name (`{hash}_sm.jpg` / `{hash}_md.jpg`), nil for anything else.
    private static func hash(ofVariant name: String) -> String? {
        for size in ArtworkSize.allCases {
            let suffix = "_\(size.rawValue).jpg"
            if name.hasSuffix(suffix), isHash(name.dropLast(suffix.count)) { return String(name.dropLast(suffix.count)) }
        }
        return nil
    }

    private static func read(_ url: URL) -> Data? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maxBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func maxPixelSize(_ size: ArtworkSize) -> Int {
        switch size {
        case .small: 64
        case .medium: 500
        }
    }

    /// Downsamples to fit within the variant's box, preserving aspect ratio and never upscaling.
    private static func resized(_ source: CGImageSource, size: ArtworkSize) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize(size), max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return result as Data
    }
}
