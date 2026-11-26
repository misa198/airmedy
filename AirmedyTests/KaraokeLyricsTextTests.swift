import AppKit
import SwiftUI
import XCTest
@testable import Airmedy

@MainActor
final class KaraokeLyricsTextTests: XCTestCase {
    func testFullscreenLyricsGrowAwayFromTheirAlignedEdge() throws {
        let width: CGFloat = 212
        for trailing in [false, true] {
            func row(scale: Double) throws -> NSBitmapImageRep {
                try bitmap(LyricsRowEffects(opacity: 1, blur: 0, scale: scale,
                                           scaleInset: FullscreenLyricAppearance.scaleInset(for: width),
                                           trailing: trailing) { _ in
                    Color.white.frame(width: 100, height: 20)
                        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
                }.frame(width: width))
            }

            let idle = try row(scale: 1)
            let active = try row(scale: FullscreenLyricAppearance.activeScale)
            let alignedEdge = NSRect(x: trailing ? width - 1 : 0, y: 10, width: 1, height: 1)
            let growth = NSRect(x: trailing ? width - 105 : 102, y: 10, width: 3, height: 1)
            XCTAssertEqual(brightness(idle, in: alignedEdge), 1, accuracy: 0.01)
            XCTAssertEqual(brightness(active, in: alignedEdge), 1, accuracy: 0.01)
            XCTAssertEqual(brightness(idle, in: growth), 0, accuracy: 0.01)
            XCTAssertEqual(brightness(active, in: growth), 1, accuracy: 0.01)
        }
    }

    func testInterludeDotsUseRowFadingWithoutDimmingTwice() throws {
        let gap = LyricsTimeline.Interlude(startTime: 0, endTime: 7_000, nextGroupIndex: 1)
        for opacity in [0.1, 0.25, 0.5, 1.0] {
            for time in [-1.0, 6_999] {
                let image = try bitmap(LyricsRowEffects(opacity: opacity, blur: 1, scale: 1, scaleInset: 0) { alpha in
                    LyricsInterludeDots(gap: gap, milliseconds: time, isBrowsing: false,
                                        isDuet: false, rowOpacity: alpha)
                }.padding(8))
                let expectedOpacity = time < 0 ? min(opacity, 0.35) : opacity
                let reference = try bitmap(LyricsInterludeDots(gap: gap, milliseconds: time,
                                                              isBrowsing: true, isDuet: false)
                    .compositingGroup()
                    .blur(radius: 1)
                    .opacity(expectedOpacity)
                    .padding(8))
                let bounds = NSRect(x: 0, y: 0, width: reference.pixelsWide, height: reference.pixelsHigh)
                XCTAssertEqual(brightness(image, in: bounds), brightness(reference, in: bounds), accuracy: 0.001)
            }
        }
    }

    func testGlowRespectsFullscreenAndBrowsing() throws {
        func render(glow: Bool, immersive: Bool = true, highlighted: Bool = true,
                    browsing: Bool = false) throws -> NSBitmapImageRep {
            try bitmap(PlaybackLyricLine(
                line: LyricLine(words: [LyricWord(startTime: 0, endTime: 2_000, word: "MMMM")]),
                auxiliary: nil, choices: LyricsAuxiliaryChoices(), highlighted: highlighted,
                hasWordTiming: true, isBrowsing: browsing, time: 1_000, inactiveOpacity: 0.35,
                immersive: immersive, glowEnabled: glow
            )
            .environment(\.themePalette, ThemePalette(theme: .dark))
            .frame(width: 240)
            .padding(20))
        }
        let off = try render(glow: false)
        let on = try render(glow: true)
        let bounds = NSRect(x: 0, y: 0, width: off.pixelsWide, height: off.pixelsHigh)
        XCTAssertGreaterThan(brightness(on, in: bounds), brightness(off, in: bounds))
        for (immersive, browsing) in [(false, false), (true, true)] {
            let enabled = try render(glow: true, immersive: immersive,
                                     browsing: browsing)
            let disabled = try render(glow: false, immersive: immersive,
                                      browsing: browsing)
            let area = NSRect(x: 0, y: 0, width: enabled.pixelsWide, height: enabled.pixelsHigh)
            XCTAssertEqual(brightness(enabled, in: area), brightness(disabled, in: area), accuracy: 0.001)
        }
    }

    func testWordGlowMatchesDesktopAttackAndRelease() {
        for (time, expected) in [(900.0, 0.0), (1_000, 0), (1_090, 0.5), (1_180, 1),
                                 (2_000, 1), (2_250, 0.5), (2_500, 0), (3_000, 0)] {
            XCTAssertEqual(KaraokeLyricsText.wordGlow(startTime: 1_000, endTime: 2_000, at: time), expected, accuracy: 0.001)
        }
        XCTAssertEqual(KaraokeLyricsText.wordGlow(startTime: 1_000, endTime: 1_100, at: 1_050), 0.5, accuracy: 0.001)
        XCTAssertEqual(KaraokeLyricsText.wordGlow(startTime: 1_000, endTime: 1_000, at: 1_000), 0)
        XCTAssertEqual(KaraokeLyricsText.wordGlow(startTime: 2_000, endTime: 1_000, at: 1_500), 0)
    }

    func testGlowFollowsSungFragmentsAndExpiresWithoutChangingSweep() throws {
        func render(_ text: String, time: Double, glow: Bool) throws -> NSBitmapImageRep {
            try bitmap(KaraokeLyricsText(words: [LyricWord(startTime: 1_000, endTime: 2_000, word: text)],
                                        milliseconds: time, dimmedOpacity: 0.35, dimmedColor: nil,
                                        foreground: .white, glowEnabled: glow)
                .foregroundStyle(.white)
                .padding(16))
        }
        for text in ["MMMM     MMMM", "MMMM\nMMMM"] {
            let on = try render(text, time: 1_500, glow: true)
            let off = try render(text, time: 1_500, glow: false)
            XCTAssertEqual(on.pixelsWide, off.pixelsWide)
            XCTAssertEqual(on.pixelsHigh, off.pixelsHigh)
            let bounds = NSRect(x: 0, y: 0, width: on.pixelsWide, height: on.pixelsHigh)
            XCTAssertGreaterThan(brightness(on, in: bounds), brightness(off, in: bounds))
            let unsung = text.contains("\n")
                ? NSRect(x: 16, y: on.pixelsHigh - 28, width: on.pixelsWide - 32, height: 12)
                : NSRect(x: on.pixelsWide - 40, y: 16, width: 24, height: on.pixelsHigh - 32)
            XCTAssertEqual(brightness(on, in: unsung), brightness(off, in: unsung), accuracy: 0.001)
            for time in [900.0, 1_000, 2_500, 3_000] {
                let enabled = try render(text, time: time, glow: true)
                let disabled = try render(text, time: time, glow: false)
                XCTAssertEqual(brightness(enabled, in: bounds), brightness(disabled, in: bounds), accuracy: 0.001)
            }
        }
    }

    func testEnteringActiveRowDoesNotFlashUnsungWordsDarker() throws {
        var previous: CGFloat = 0
        for opacity in [0.25, 0.3, 0.35, 0.5, 0.75, 1.0] {
            let image = try bitmap(LyricsRowEffects(opacity: opacity, blur: 0, scale: 1, scaleInset: 0) { alpha in
                KaraokeLyricsText(words: [LyricWord(startTime: 1_000, endTime: 2_000, word: "MMMM")],
                                  milliseconds: 1_000, dimmedOpacity: 0.35, dimmedColor: nil,
                                  foreground: .white, rowOpacity: alpha)
                    .foregroundStyle(.white)
            })
            let reference = try bitmap(Text(verbatim: "MMMM").foregroundStyle(.white).opacity(min(opacity, 0.35)))
            let bounds = NSRect(x: 0, y: 0, width: reference.pixelsWide, height: reference.pixelsHigh)
            let level = brightness(image, in: bounds)
            XCTAssertEqual(level, brightness(reference, in: bounds), accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(level + 0.01, previous)
            previous = level
        }
    }

    func testRomanizedPairsWrapTogetherAndDuetRowsAlignTrailing() throws {
        let image = try bitmap(RomanizedLyricsLayout(trailing: true) {
            ForEach(0..<2) { _ in
                VStack(spacing: 1) {
                    Color.white.frame(width: 30, height: 10)
                    Color.white.frame(width: 20, height: 8)
                }
            }
        }.frame(width: 48))

        XCTAssertEqual(image.pixelsHigh, 41)
        for y in [4, 15, 26, 37] {
            XCTAssertEqual(brightness(image, in: NSRect(x: 26, y: y, width: 16, height: 1)), 1, accuracy: 0.01)
            XCTAssertEqual(brightness(image, in: NSRect(x: 0, y: y, width: 18, height: 1)), 0, accuracy: 0.01)
        }
    }

    func testMidpointLightsOnlyTheLeadingHalfOfATimedWord() throws {
        let start = try render("MMMM", at: 1_000)
        let middle = try render("MMMM", at: 1_500)
        let end = try render("MMMM", at: 2_000)
        let leading = NSRect(x: 0, y: 0, width: middle.pixelsWide / 2, height: middle.pixelsHigh)
        let trailing = leading.offsetBy(dx: leading.width, dy: 0)
        XCTAssertGreaterThan(brightness(middle, in: leading), brightness(start, in: leading) * 2)
        XCTAssertEqual(brightness(middle, in: trailing), brightness(start, in: trailing), accuracy: 0.01)
        XCTAssertGreaterThan(brightness(end, in: trailing), brightness(middle, in: trailing) * 2)
    }

    func testWrappedFragmentsShareTheSameSweep() throws {
        let middle = try render("MMMM\nMMMM", at: 1_500)
        let end = try render("MMMM\nMMMM", at: 2_000)
        let first = NSRect(x: 0, y: 0, width: middle.pixelsWide, height: middle.pixelsHigh / 2)
        let second = first.offsetBy(dx: 0, dy: first.height)
        XCTAssertEqual(brightness(middle, in: first), brightness(end, in: first), accuracy: 0.01)
        XCTAssertGreaterThan(brightness(end, in: second), brightness(middle, in: second) * 2)
    }

    func testUnsungGlyphsMatchInactiveTextInBothContrastModes() throws {
        let text = "MMMM"
        let dimmedColor = Color(red: 0.25, green: 0.5, blue: 0.75)
        for color in [nil, dimmedColor] {
            let start = try render(text, at: 1_000, dimmedOpacity: 0.4, dimmedColor: color)
            let inactive = try bitmap(Text(verbatim: text)
                .foregroundStyle(color ?? .white)
                .opacity(color == nil ? 0.4 : 1))
            XCTAssertEqual(start.pixelsWide, inactive.pixelsWide)
            XCTAssertEqual(start.pixelsHigh, inactive.pixelsHigh)
            // The renderer's compositing layer can rasterize antialiased edges differently from plain Text.
            func glyphColor(_ image: NSBitmapImageRep) throws -> NSColor {
                var brightest = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        if pixel.blueComponent > brightest.blueComponent { brightest = pixel }
                    }
                }
                return brightest
            }
            let actual = try glyphColor(start)
            let expected = try glyphColor(inactive)
            XCTAssertGreaterThan(expected.blueComponent, 0)
            XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.02)
            XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.02)
            XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.02)
        }
    }

    func testBrowsingBrightensUnsungTextThroughIntermediateShades() throws {
        for color in [nil, Color.gray] {
            let dimmed = try render("MMMM", at: 1_000, dimmedColor: color)
            let transitioning = try render("MMMM", at: 1_000, dimmedColor: color, dimming: 0.5)
            let browsing = try render("MMMM", at: 1_000, dimmedColor: color, dimming: 0)
            let sung = try render("MMMM", at: 2_000, dimmedColor: color)
            let bounds = NSRect(x: 0, y: 0, width: sung.pixelsWide, height: sung.pixelsHigh)
            XCTAssertGreaterThan(brightness(transitioning, in: bounds), brightness(dimmed, in: bounds))
            XCTAssertGreaterThan(brightness(browsing, in: bounds), brightness(transitioning, in: bounds))
            XCTAssertEqual(brightness(browsing, in: bounds), brightness(sung, in: bounds), accuracy: 0.01)
        }
    }

    func testAuxiliaryLyricsBrightenThroughIntermediateShadesInBothContrastModes() throws {
        let palette = ThemePalette(theme: .dark)
        let dimReference = try bitmap(Text(verbatim: "MMMM").foregroundStyle(palette.text).opacity(0.5))
        for increasedContrast in [false, true] {
            let levels = try [0.4, 0.7, 1.0].map { opacity in
                let image = try bitmap(AuxiliaryLyricText(text: "MMMM", opacity: opacity,
                                                        increasedContrast: increasedContrast, animation: nil)
                    .environment(\.themePalette, palette))
                return brightness(image, in: NSRect(x: 0, y: 0, width: image.pixelsWide, height: image.pixelsHigh))
            }
            XCTAssertGreaterThan(levels[1], levels[0])
            XCTAssertGreaterThan(levels[2], levels[1])
            if !increasedContrast {
                let bounds = NSRect(x: 0, y: 0, width: dimReference.pixelsWide, height: dimReference.pixelsHigh)
                XCTAssertGreaterThan(levels[0], brightness(dimReference, in: bounds))
            }
        }
    }

    private func render(_ text: String, at milliseconds: Double, dimmedOpacity: Double = 0.35,
                        dimmedColor: Color? = nil, dimming: Double = 1) throws -> NSBitmapImageRep {
        try bitmap(KaraokeLyricsText(words: [LyricWord(startTime: 1_000, endTime: 2_000, word: text)],
                                    milliseconds: milliseconds, dimmedOpacity: dimmedOpacity, dimmedColor: dimmedColor,
                                    foreground: .white, dimming: dimming)
            .foregroundStyle(.white))
    }

    private func bitmap(_ content: some View) throws -> NSBitmapImageRep {
        let view = content
            .font(.system(size: 32, design: .monospaced))
            .background(.black)
        let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
        return NSBitmapImageRep(cgImage: image)
    }

    private func brightness(_ bitmap: NSBitmapImageRep, in rect: NSRect) -> CGFloat {
        var total: CGFloat = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                total += bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0
            }
        }
        return total / (rect.width * rect.height)
    }
}
