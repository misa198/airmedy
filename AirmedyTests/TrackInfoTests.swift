import XCTest
@testable import Airmedy

final class TrackInfoTests: XCTestCase {
    func testAudioQualityTiersAndLegacyContainers() {
        XCTAssertEqual(AudioQuality(track: Track(format: "MP3")), .lossy)
        XCTAssertEqual(AudioQuality(track: Track(sampleRate: 44_100, bitDepth: 16, format: "flac")), .lossless)
        XCTAssertEqual(AudioQuality(track: Track(sampleRate: 96_000, bitDepth: 24, format: "flac")), .hiRes)
        XCTAssertEqual(AudioQuality(track: Track(sampleRate: 48_000, bitDepth: 24, format: "flac")), .hiRes)
        XCTAssertEqual(AudioQuality(track: Track(sampleRate: 96_000, bitDepth: 16, format: "flac")), .hiRes)
        XCTAssertEqual(AudioQuality(track: Track(sampleRate: 48_000, bitDepth: 16, format: "flac")), .lossless)
        XCTAssertEqual(AudioQuality(track: Track(format: "dsf")), .dsd)
        XCTAssertEqual(AudioQuality(track: Track(bitDepth: 16, format: "m4a", codec: "aac")), .lossy)
        XCTAssertEqual(AudioQuality(track: Track(bitDepth: 16, format: "m4a", codec: "alac")), .lossless)
        XCTAssertNil(AudioQuality(track: Track(bitrate: 1000, sampleRate: 44_100, format: "m4a")))
        XCTAssertNil(AudioQuality(track: Track(format: "mp4")))
    }

    @MainActor
    func testDetailsOmitEmptyTagsAndFormatPresentValues() {
        let locale = Locale(identifier: "en_US")
        let track = Track(path: "/music/Song.flac", releaseDate: "2024-06", originalDate: "1998",
                          trackNumber: 2, totalTracks: 9, discNumber: 1, totalDiscs: 1,
                          duration: 75, sampleRate: 44_100, bitDepth: 24, copyright: "© Example", fileSize: 1536)
        XCTAssertEqual(TrackInfoDetails.title(for: track), "Song")
        XCTAssertNil(TrackInfoDetails.title(for: Track()))
        let fields = Dictionary(uniqueKeysWithValues: TrackInfoDetails.rows(for: track, locale: locale))
        XCTAssertEqual(fields["track_info.copyright"], "© Example")
        XCTAssertEqual(fields["track_info.year"], "2024")
        XCTAssertEqual(fields["track_info.bit_depth"], "24-bit")
        XCTAssertEqual(fields["track_info.sample_rate"], "44.1 kHz")
        XCTAssertEqual(fields["track_info.duration"], "1:15")
        XCTAssertEqual(fields["track_info.track"], "2 / 9")
        XCTAssertEqual(fields["track_info.disc"], "1")
        XCTAssertEqual(fields["track_info.file_size"], "1.5 KB")
        XCTAssertEqual(fields["track_info.file_path"], track.path)
        XCTAssertNil(fields["track_info.bpm"])
        XCTAssertNil(fields["track_info.codec"])
    }
}
