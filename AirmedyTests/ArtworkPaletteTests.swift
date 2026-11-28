import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Airmedy

/// Ported from desktop `internal/infra/artwork/palette_test.go`.
final class ArtworkPaletteTests: XCTestCase {
    private typealias RGB = ArtworkPalette.RGB

    func testLargeWhiteBackgroundKeepsAccent() {
        let pixels = [RGB](repeating: RGB(r: 254, g: 254, b: 254), count: 90) + [RGB](repeating: RGB(r: 190, g: 35, b: 55), count: 10)
        let centers = ArtworkPalette.kMeans(pixels, k: 3, iterations: 10)
        let vibrant = centers[ArtworkPalette.mostVibrant(centers, counts: [90, 10, 0])]
        XCTAssertTrue(vibrant.r >= 150 && vibrant.g <= 100 && vibrant.b <= 100, "\(vibrant)")
    }

    func testMostVibrantRejectsMicroAccent() {
        let centers = [RGB(r: 164, g: 198, b: 233), RGB(r: 56, g: 94, b: 112), RGB(r: 183, g: 94, b: 96)]
        XCTAssertEqual(ArtworkPalette.mostVibrant(centers, counts: [3993, 90, 13]), 0)
    }

    func testMutedIgnoresTinyRemainingCluster() {
        let centers = [RGB(r: 8, g: 9, b: 68), RGB(r: 253, g: 253, b: 163), RGB(r: 161, g: 115, b: 135)]
        let backdrop = RGB(r: 32, g: 34, b: 76)
        XCTAssertEqual(ArtworkPalette.muted(centers, counts: [3690, 381, 25], vibrant: 1, dominant: 0, backdrop: backdrop), backdrop)
        XCTAssertEqual(ArtworkPalette.muted(centers, counts: [2043, 1473, 580], vibrant: 2, dominant: 0, backdrop: backdrop), centers[1])
    }

    func testAverageHexAndFallback() {
        XCTAssertEqual(ArtworkPalette.average([RGB(r: 20, g: 40, b: 60), RGB(r: 40, g: 60, b: 80)]), RGB(r: 30, g: 50, b: 70))
        XCTAssertEqual(ArtworkPalette.hex(RGB(r: 255, g: 0, b: 0)), "#FF0000")
        XCTAssertEqual(ArtworkPalette.hex(RGB(r: 0, g: 0, b: 255)), "#0000FF")
        XCTAssertEqual(ArtworkPalette.extract(pixels: [], backdropPixels: []), ArtworkPalette.fallback)
    }

    func testReaderExtractsSolidArtworkAndRejectsInvalidKeys() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let key = String(repeating: "a", count: 64) + ".png"
        try Self.solidPNG(red: 220, green: 10, blue: 30).write(to: directory.appendingPathComponent(key))
        let reader = ArtworkPaletteReader(directory: directory)

        let extracted = try await reader.palette(for: key)
        let colors = try XCTUnwrap(extracted)
        for hex in [colors.vibrant, colors.muted, colors.dominant, colors.backdrop] {
            let rgb = try XCTUnwrap(UInt32(hex.dropFirst(), radix: 16), hex)
            XCTAssertEqual(Int(rgb >> 16), 220, accuracy: 3, hex)
            XCTAssertEqual(Int((rgb >> 8) & 255), 10, accuracy: 3, hex)
        }
        let missing = try await reader.palette(for: String(repeating: "b", count: 64) + ".png")
        XCTAssertNil(missing)
        let traversal = try await reader.palette(for: "../" + key)
        XCTAssertNil(traversal)
    }

    @MainActor
    func testBarColorsReachReadableContrast() throws {
        let background = NSColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1)
        let foreground = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        // Pale yellow is unreadable on a light pill and must be pulled toward the label color.
        let accent = try XCTUnwrap(TrayBarColors.color(hex: "#FFF2A0"))
        let readable = TrayBarColors.readable(accent, foreground: foreground, background: background)
        XCTAssertGreaterThanOrEqual(TrayBarColors.contrast(readable, background), 3)
        XCTAssertLessThan(TrayBarColors.luminance(readable), TrayBarColors.luminance(background))
        // A readable accent is kept as is.
        let red = try XCTUnwrap(TrayBarColors.color(hex: "#B91C1C"))
        let kept = try XCTUnwrap(TrayBarColors.readable(red, foreground: foreground, background: background).usingColorSpace(.sRGB))
        XCTAssertEqual(kept.redComponent, red.redComponent, accuracy: 0.001)
        XCTAssertEqual(kept.greenComponent, red.greenComponent, accuracy: 0.001)
        XCTAssertEqual(kept.blueComponent, red.blueComponent, accuracy: 0.001)
        XCTAssertEqual(kept.alphaComponent, red.alphaComponent, accuracy: 0.001)
        XCTAssertNil(TrayBarColors.color(hex: "red"))
    }

    func testPlaybackAppliesOnlyCurrentArtworkPalette() async throws {
        let repository = PaletteRepository()
        let palette = GatedPalette()
        let playback = PlaybackService(repository: repository, audio: PaletteAudio(), power: PalettePower(),
                                       notifier: PaletteNotifier(), palette: palette)
        let updates = await playback.updates()
        try await playback.start() // Restores track "a", whose extraction stays pending.
        try await playback.playTracks(["a", "b"], start: "b")

        var iterator = updates.makeAsyncIterator()
        while let value = await iterator.next(), value.theme == nil {}
        await palette.release("a") // The stale result for the previous artwork arrives late.
        try await Task.sleep(for: .milliseconds(100))
        let snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.current?.id, "b")
        XCTAssertEqual(snapshot.theme?.vibrant, "#00FF00")
        try await playback.shutdown()
    }

    private static func solidPNG(red: UInt8, green: UInt8, blue: UInt8) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private actor GatedPalette: ArtworkPaletteExtractor {
    private var waiting: CheckedContinuation<Void, Never>?
    private var released = false

    func palette(for key: String) async throws -> ThemeColors? {
        if key == "a", !released { await withCheckedContinuation { waiting = $0 } }
        let hex = key == "a" ? "#FF0000" : "#00FF00"
        return ThemeColors(vibrant: hex, muted: hex, dominant: hex, backdrop: hex)
    }

    func release(_ key: String) {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

private actor PaletteRepository: PlaybackRepository {
    private let tracks = ["a", "b"].map { Track(id: $0, path: "/Music/\($0).mp3", title: $0, duration: 100, artworkKey: $0) }

    func playbackTracks(offset: Int, limit: Int) -> [Track] { Array(tracks.dropFirst(offset).prefix(limit)) }
    func samplePlaybackTracks(limit: Int) -> [Track] { Array(tracks.prefix(limit)) }
    func recentlyAddedTracks(limit: Int) -> [Track] { Array(tracks.prefix(limit)) }
    func albumTracks(id: String, offset: Int, limit: Int?) -> [Track] { [] }
    func playbackTracks(ids: [String]) -> [Track] { ids.compactMap { id in tracks.first { $0.id == id } } }
    func accessibleFolder(for path: String) -> AccessibleFolder? { AccessibleFolder(id: "music", path: "/Music", bookmark: Data()) }
    func loadPlayback() -> SavedPlayback {
        var saved = SavedPlayback()
        saved.original = ["a", "b"]
        saved.order = ["a", "b"]
        saved.currentID = "a"
        return saved
    }
    func savePlayback(_ state: SavedPlayback) {}
    func analysisEnabled() -> Bool { false }
    func similarTracks(seedID: String, excluding ids: [String], limit: Int) -> [Track] { [] }
    func gainMetrics(trackID: String, albumID: String?) -> GainMetrics? { nil }
}

private actor PaletteAudio: PlaybackAudio {
    func prepare() {}
    func supportsStereoWidth() -> Bool { true }
    func load(path: String, folder: AccessibleFolder) {}
    func enqueue(path: String, folder: AccessibleFolder) {}
    func clearEnqueued() {}
    func setCrossfade(_ seconds: Double) {}
    func beginCrossfade(duration: Double, nextGainDB: Double) {}
    func startPreloaded(nextGainDB: Double) {}
    func finishCrossfade() {}
    func applyEQ(profile: EQProfile, enabled: Bool, preamp: Double, width: Double) {}
    func preampGain(_ db: Double) {}
    func play() {}
    func pause() {}
    func stop() {}
    func seek(_ seconds: Double) {}
    func volume(_ value: Double, muted: Bool) {}
    func position() -> Double { 0 }
    func events() -> AsyncStream<PlaybackEvent> { AsyncStream { $0.finish() } }
    func nowPlaying(track: Track?, state: PlaybackState, position: Double, revision: UInt64) {}
    func close() {}
}

private actor PalettePower: PlaybackPower {
    func setActive(_ active: Bool) {}
}

private actor PaletteNotifier: TrackTransitionNotifier {
    func notify(_ track: Track) {}
}
