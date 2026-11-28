import XCTest
@testable import Airmedy

final class PlaybackPolicyTests: XCTestCase {
    func testAlbumGainNeedsContinuousAlbumRunAndClampsPeak() {
        var track = Track()
        track.albumID = "album"
        var next = Track()
        next.albumID = "album"
        let metrics = GainMetrics(loudnessLUFS: -20, truePeak: -3, albumAverageLUFS: -16)

        XCTAssertEqual(NormalizationPolicy.gain(track: track, next: next, metrics: metrics,
                                                mode: .album, target: -14, preventClip: false), 2)
        XCTAssertEqual(NormalizationPolicy.gain(track: track, next: nil, metrics: metrics,
                                                mode: .album, target: -14, preventClip: true), 3)
        track.albumID = nil
        next.albumID = nil
        XCTAssertEqual(NormalizationPolicy.gain(track: track, next: next, metrics: metrics,
                                                mode: .album, target: -14, preventClip: false), 6)
    }

    func testBuiltInEQPresetsHaveTenSupportedBands() {
        XCTAssertEqual(EQPreset.builtIns.count, 31)
        XCTAssertEqual(Set(EQPreset.builtIns.map(\.id)).count, EQPreset.builtIns.count)
        XCTAssertTrue(EQPreset.builtIns.allSatisfy(EQPreset.valid))
    }
}
