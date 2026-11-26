import SwiftUI
import XCTest
@testable import Airmedy

final class LyricsAuxiliaryTracksTests: XCTestCase {
    @MainActor
    func testSelectsOnlyTheRequestedLanguageForEachLine() throws {
        let first = LyricLine(
            translations: [.init(language: "en", text: "English"), .init(language: "vi", text: " Vietnamese ")],
            romanizations: [.init(language: "ja-Kana", text: "Katakana"),
                            .init(language: "ja-Latn", text: "Kore", alignedWords: ["Ko", "re"])],
            startTime: 0, endTime: 1_000)
        let second = LyricLine(
            translations: [.init(language: "en", text: "English only")],
            romanizations: [.init(language: "ja-Latn", text: "Latin only")], startTime: 1_000, endTime: 2_000)
        let tracks = try LyricsAuxiliaryTracks(timeline: .init(lines: [first, second], format: .ttml))
        let selection = LyricsAuxiliarySelection()
        let row = tracks.lines[0][0]
        XCTAssertEqual(tracks.romanizations, [.language("ja-Kana"), .language("ja-Latn")])
        XCTAssertEqual(tracks.translations, [.language("en"), .language("vi")])
        XCTAssertFalse(tracks.hasSelection(selection.choices))
        XCTAssertTrue(tracks.hasSelection(.init(romanization: .language("ja-Kana"))))
        XCTAssertTrue(tracks.hasSelection(.init(translation: .language("vi"))))
        XCTAssertNil(row.romanization(for: selection.choices))
        XCTAssertNil(row.translation(for: selection.choices))

        selection.choices = .init(romanization: .language("ja-Kana"), translation: .language("vi"))
        XCTAssertEqual(row.romanization(for: selection.choices)?.text, "Katakana")
        XCTAssertEqual(row.romanization(for: selection.choices)?.alignedWords, [])
        XCTAssertEqual(row.translation(for: selection.choices), "Vietnamese")
        XCTAssertNil(tracks.lines[1][0].romanization(for: selection.choices))
        XCTAssertNil(tracks.lines[1][0].translation(for: selection.choices))

        let nextTrack = try LyricsAuxiliaryTracks(timeline: .init(lines: [second], format: .ttml))
        XCTAssertFalse(nextTrack.hasSelection(selection.choices))
        XCTAssertNil(nextTrack.lines[0][0].romanization(for: selection.choices))
        XCTAssertNil(nextTrack.lines[0][0].translation(for: selection.choices))
        XCTAssertEqual(row.romanization(for: selection.choices)?.text, "Katakana")
        XCTAssertEqual(row.translation(for: selection.choices), "Vietnamese")

        selection.choices.romanization = .language("ja-Latn")
        selection.choices.translation = nil
        XCTAssertEqual(row.romanization(for: selection.choices)?.text, "Kore")
        XCTAssertEqual(row.romanization(for: selection.choices)?.alignedWords, ["Ko", "re"])
        XCTAssertNil(row.translation(for: selection.choices))
    }

    func testKeepsUntaggedSlotsAndDropsBlankText() throws {
        let first = LyricLine(translations: [.init(language: nil, text: " "),
                                            .init(language: "en", text: "\n"),
                                            .init(language: nil, text: "Second translation")],
                              startTime: 0, endTime: 1_000)
        let second = LyricLine(translations: [.init(language: nil, text: "First translation")],
                               startTime: 1_000, endTime: 2_000)
        let tracks = try LyricsAuxiliaryTracks(timeline: .init(lines: [first, second], format: .lrc))
        let secondChoice = LyricsAuxiliaryChoices(translation: .untagged(2))
        XCTAssertEqual(Set(tracks.translations), [.untagged(1), .untagged(2)])
        XCTAssertTrue(tracks.romanizations.isEmpty)
        XCTAssertEqual(tracks.lines[0][0].translation(for: secondChoice), "Second translation")
        XCTAssertNil(tracks.lines[1][0].translation(for: secondChoice))
    }
}

final class LyricsCreditTests: XCTestCase {
    @MainActor
    func testFooterKeepsLocalizedPrefixAndNativeClickableLinks() throws {
        let credit = try XCTUnwrap(LyricsCreditRow.parse("**Provider** [website](https://example.com)"))
        let host = NSHostingView(rootView: LyricsCreditFooter(credit: credit)
            .environment(\.locale, Locale(identifier: "vi")))
        host.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
        host.layoutSubtreeIfNeeded()
        func textView(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap { textView(in: $0) }.first
        }
        let view = try XCTUnwrap(textView(in: host))
        XCTAssertEqual(view.string, "Nguồn: Provider website")
        XCTAssertFalse(view.isEditable)
        XCTAssertTrue(view.isSelectable)
        let body = view.attributedString()
        let linkIndex = (view.string as NSString).range(of: "website").location
        XCTAssertEqual(body.attribute(.link, at: linkIndex, effectiveRange: nil) as? URL,
                       URL(string: "https://example.com"))
        XCTAssertTrue(view.linkTextAttributes?[.cursor] as? NSCursor === NSCursor.pointingHand)
        XCTAssertEqual(view.linkTextAttributes?[.underlineStyle] as? Int, NSUnderlineStyle.single.rawValue)
    }

    func testEmptyCreditsHaveNoRow() {
        XCTAssertNil(LyricsCreditRow.parse(""))
        XCTAssertNil(LyricsCreditRow.parse(" \n\t "))
    }

    func testMarkdownCreditPreservesTextLineBreaksAndWebLinks() throws {
        let credit = try XCTUnwrap(LyricsCreditRow.parse("  **Nguồn**\n[provider](https://example.com)  "))
        XCTAssertEqual(String(credit.characters), "Nguồn\nprovider")
        XCTAssertTrue(credit.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertEqual(credit.runs.compactMap(\.link), [URL(string: "https://example.com")!])
        XCTAssertTrue(credit.runs.filter { $0.link != nil }.allSatisfy { $0.underlineStyle == .single })
    }

    func testCreditOmitsImagesIncludingLinkedImagesAndTheirAltText() throws {
        let credit = try XCTUnwrap(LyricsCreditRow.parse(
            "![logo](https://example.com/logo.png)[provider](https://example.com)[![badge](https://example.com/badge.png)](https://example.com)"))
        XCTAssertEqual(String(credit.characters), "provider")
        XCTAssertFalse(credit.runs.contains { $0.imageURL != nil })
        XCTAssertNil(LyricsCreditRow.parse(" ![logo](https://example.com/logo.png) "))
    }

    func testCreditCannotOpenLocalFilesOrCustomHandlers() throws {
        let credit = try XCTUnwrap(LyricsCreditRow.parse(
            "[file](file:///tmp/lyrics) [custom](airmedy://play) [web](http://example.com)"))
        XCTAssertEqual(String(credit.characters), "file custom web")
        XCTAssertEqual(credit.runs.compactMap(\.link), [URL(string: "http://example.com")!])
    }
}
