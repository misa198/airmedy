import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated struct NativeMetadataArtworkFiles: MetadataArtworkFiles {
    private static let maxBytes = 32 * 1024 * 1024

    @concurrent func read(_ url: URL) async throws -> Data {
        guard url.isFileURL else { throw MetadataEditError.invalidArtwork }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, (1...Self.maxBytes).contains(size) else {
            throw MetadataEditError.invalidArtwork
        }
        try Task.checkCancellation()
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: Self.maxBytes + 1) ?? Data()
        _ = try Self.mime(data)
        try Task.checkCancellation()
        return data
    }

    @concurrent func export(_ data: Data, to url: URL) async throws {
        guard url.isFileURL else { throw MetadataEditError.invalidArtwork }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    static func mime(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= Self.maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).map({ $0 as String }),
              [UTType.jpeg.identifier, UTType.png.identifier].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16_384, height <= 16_384,
              width * height <= 40_000_000,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw MetadataEditError.invalidArtwork }
        return type == UTType.png.identifier ? "image/png" : "image/jpeg"
    }
}
