import XCTest
@testable import Airmedy

final class LyricifySyllableParserTests: XCTestCase {
    func testSyllableTimingAndVocalProperties() {
        let result = LyricifySyllableParser.parse("""
        [5]Hello(1000,400) world(1500,500)
        [8]（echo(1100,400) back）(1600,300)
        [4](Main)(2100,200)
        [0](Echo)(2200,200)
        [0]Overflow(\(Int.max),1)
        [0]Untimed
        """)
        XCTAssertEqual(result.lines.map(\.isBG), [false, true, false, true])
        XCTAssertEqual(result.lines.map(\.isDuet), [true, true, false, false])
        XCTAssertEqual(result.lines.map(\.startTime), [1_000, 1_100, 2_100, 2_200])
        XCTAssertEqual(result.lines.map(\.endTime), [2_000, 1_900, 2_300, 2_400])
        XCTAssertEqual(result.lines.map { $0.words.map(\.word) }, [
            ["Hello", " world"], ["echo", " back"], ["(Main)"], ["Echo"]
        ])
    }

    func testQuickExportMatchesSparseAndRepeatedAuxiliaryTimestamps() {
        let result = LyricifySyllableParser.parseQuickExport("""
        [Lyricify Quick Export]
        [version:1.0]
        [lyrics: format@Lyricify Syllable]
        [4]A(1000,500)
        [8]B(1000,500)
        [4]C(2000,500)
        [translation: format@LRC]
        [00:00.500]Unmatched
        [00:02.000]Third
        [00:01.000]First
        [00:01.000]Second
        [pronunciation: format@LRC, language@romaji]
        [00:02.000]See
        [notes: example]
        [00:01.000]Ignored
        """)
        XCTAssertEqual(result.lines.map(\.translatedLyric), ["First", "Second", "Third"])
        XCTAssertEqual(result.lines.map(\.romanLyric), ["", "", "See"])
        XCTAssertEqual(result.lines[0].translations, [LyricAuxiliaryText(language: nil, text: "First")])
        XCTAssertEqual(result.lines[2].romanizations, [LyricAuxiliaryText(language: nil, text: "See")])
    }
}

final class LyricifyLinesParserTests: XCTestCase {
    func testAbsoluteEndTimesAndBackgroundVocals() {
        let result = LyricifyLinesParser.parse(
            "[type:LyricifyLines]\r\n[1000,3000] Hello world \r\n"
            + "[1500,2000]（ oh yeah ）\n[3000,3000]Empty span\n[3000,2000]Reversed span\n"
            + "[3000,4000]  \n[3000,4000]( )\n[3000,99999999999999999999]Overflow"
        )
        XCTAssertEqual(result.lines, [
            LyricLine(words: [LyricWord(startTime: 1_000, endTime: 3_000, word: "Hello world")],
                      startTime: 1_000, endTime: 3_000),
            LyricLine(words: [LyricWord(startTime: 1_500, endTime: 2_000, word: "oh yeah")],
                      isBG: true, startTime: 1_500, endTime: 2_000)
        ])
    }
}

final class YRCLyricsParserTests: XCTestCase {
    func testAbsoluteTimestampsAndBackgroundVocals() {
        let result = DurationLyricsParser.parse(
            "{\"t\":0,\"c\":[]}\r\n[1000,1200](1100,350,0)Hi (1500,500,0)there(x)\r\n"
            + "[1500,500](1500,200,0)（oh (1700,300,0)yeah）",
            format: .yrc
        )
        XCTAssertEqual(result.lines, [
            LyricLine(words: [
                LyricWord(startTime: 1_100, endTime: 1_450, word: "Hi "),
                LyricWord(startTime: 1_500, endTime: 2_000, word: "there(x)")
            ], startTime: 1_000, endTime: 2_200),
            LyricLine(words: [
                LyricWord(startTime: 1_500, endTime: 1_700, word: "oh "),
                LyricWord(startTime: 1_700, endTime: 2_000, word: "yeah")
            ], isBG: true, startTime: 1_500, endTime: 2_000)
        ])
    }

    func testSkipsUntimedLinesAndOverflowingTimestamps() {
        let result = DurationLyricsParser.parse("""
        [0,10]No word timestamps
        [0,10](0,10,1)Unsupported timestamp
        [0,10](0,10,0)
        [-1,10](0,10,0)Invalid start
        [\(Int.max),1](0,10,0)Overflowing line end
        [0,10](\(Int.max),1,0)Overflowing word end
        [0,10](0,10,0)Valid
        """, format: .yrc)
        XCTAssertEqual(result.lines.map(\.words), [[LyricWord(startTime: 0, endTime: 10, word: "Valid")]])
    }
}

final class QRCLyricsParserTests: XCTestCase {
    func testSuffixTimestampsPreserveSpacesAndParentheses() {
        let result = DurationLyricsParser.parse(
            "[ti:Song]\r\n[1000,1200]  A(x)B(1100,350) C(1500,500)\r\n"
            + "[1500,500]（oh(1500,200) yeah）(1700,300)",
            format: .qrc
        )
        XCTAssertEqual(result.lines, [
            LyricLine(words: [
                LyricWord(startTime: 1_100, endTime: 1_450, word: "A(x)B"),
                LyricWord(startTime: 1_500, endTime: 2_000, word: " C")
            ], startTime: 1_000, endTime: 2_200),
            LyricLine(words: [
                LyricWord(startTime: 1_500, endTime: 1_700, word: "oh"),
                LyricWord(startTime: 1_700, endTime: 2_000, word: " yeah")
            ], isBG: true, startTime: 1_500, endTime: 2_000)
        ])
    }

    func testSkipsUntimedLinesAndOverflowingTimestamps() {
        let result = DurationLyricsParser.parse("""
        [0,10]No word timestamps
        [0,10]YRC stamp(0,10,0)
        [0,10](0,10)
        [\(Int.max),1]Overflowing line end(0,10)
        [0,10]Overflowing word end(\(Int.max),1)
        [0,10]Valid(0,10)
        """, format: .qrc)
        XCTAssertEqual(result.lines.map(\.words), [[LyricWord(startTime: 0, endTime: 10, word: "Valid")]])
    }
}

final class LrcLyricsParserTests: XCTestCase {
    func testWordSyncLinesMetadataAndComments() {
        let result = LrcLyricsParser.parse("""
        [ti:Song]\r
        [AR:A]\r
        [ar:B]\r
        [ar:A]\r
        # comment\r
        // note\r
        [00:01.00]<00:01.00>Hi <00:01.50>there<00:02.00>\r
        [00:03.2]Plain line\r
        [00:05.00]Last
        """)

        XCTAssertEqual(result.metadata, [LyricMetadataEntry(key: "ti", values: ["Song"]),
                                         LyricMetadataEntry(key: "ar", values: ["A", "B"])])
        XCTAssertEqual(result.lines.map(\.startTime), [1000, 3200, 5000])
        XCTAssertEqual(result.lines[0].words, [LyricWord(startTime: 1000, endTime: 1500, word: "Hi "),
                                               LyricWord(startTime: 1500, endTime: 2000, word: "there")])
        XCTAssertEqual(result.lines[0].endTime, 2000)
        XCTAssertEqual(result.lines[1].words, [LyricWord(startTime: 3200, endTime: 5000, word: "Plain line")])
        XCTAssertEqual(result.lines[2].endTime, LrcLyricsParser.maxTimestamp)
    }

    func testFollowUpLinesBecomeEveryTranslationOfTheirHost() {
        let result = LrcLyricsParser.parse("""
        [00:01.00]Hello
        [00:01.00]Xin chào
        Annyeong
        [00:04.00]Second
        [00:01.00]Late translation of the first line
        """)

        XCTAssertEqual(result.lines.map { $0.words.map(\.word).joined() }, ["Hello", "Second"])
        XCTAssertEqual(result.lines[0].translations.map(\.text),
                       ["Xin chào", "Annyeong", "Late translation of the first line"])
        XCTAssertEqual(result.lines[0].translations.map(\.language), [nil, nil, nil])
        XCTAssertEqual(result.lines[0].translatedLyric, "Xin chào")
        XCTAssertEqual(result.lines[0].endTime, 4000)
        XCTAssertTrue(result.lines[1].translations.isEmpty)
        XCTAssertTrue(result.translationLanguages.isEmpty)
    }

    func testRepeatedTimestampsEndTimesAndBackgroundVocals() {
        let result = LrcLyricsParser.parse("""
        [00:05.00][00:01.00]Chorus
        [00:02.00]Ends early
        [00:03.00]
        [00:06.00](Background)
        [00:07.00](partial) text
        [00:08.00]
        """)

        XCTAssertEqual(result.lines.map(\.startTime), [1000, 2000, 5000, 6000, 7000])
        XCTAssertEqual(result.lines[1].endTime, 3000)
        XCTAssertEqual(result.lines[3].words.map(\.word), ["Background"])
        XCTAssertTrue(result.lines[3].isBG)
        XCTAssertEqual(result.lines[4].words.map(\.word), ["(partial) text"])
        XCTAssertFalse(result.lines[4].isBG)
        XCTAssertEqual(result.lines[4].endTime, 8000)
    }
}

final class TTMLLyricsParserTests: XCTestCase {
    private static let multiLanguage = """
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
        xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word" xml:lang="ja">
      <head><metadata>
        <ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/>
        <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
          <translations>
            <translation xml:lang="en"><text for="L1">Hello world</text></translation>
            <translation xml:lang="vi"><text for="L1">Xin chào</text></translation>
          </translations>
          <transliterations>
            <transliteration xml:lang="ja-Latn">
              <text for="L1"><span begin="1.000" end="1.500">kon</span><span begin="1.500" end="2.000">nichiwa</span></text>
            </transliteration>
            <transliteration xml:lang="ja-Hrkt">
              <text for="L1"><span begin="1.000" end="1.500">こん</span><span begin="1.500" end="2.000">にちは</span></text>
            </transliteration>
          </transliterations>
        </iTunesMetadata>
      </metadata></head>
      <body><div>
        <p begin="1.000" end="2.000" itunes:key="L1" ttm:agent="v1"><span begin="1.000" end="1.500">今</span><span begin="1.500" end="2.000">日は</span><span ttm:role="x-roman" xml:lang="ja-Kana">コンニチハ</span></p>
        <p begin="3.000" end="5.000" itunes:key="L2" ttm:agent="v2"><span begin="3.000" end="3.500">We</span> <span begin="3.500" end="4.000">talk</span><span ttm:role="x-bg" begin="4.000" end="5.000"><span begin="4.000" end="5.000">(oh)</span></span></p>
      </div></body>
    </tt>
    """

    func testKeepsEveryTranslationAndRomanization() throws {
        let result = try TTMLLyricsParser.parse(Self.multiLanguage)
        let line = result.lines[0]

        XCTAssertEqual(line.translations.map(\.language), ["en", "vi"])
        XCTAssertEqual(line.translations.map(\.text), ["Hello world", "Xin chào"])
        XCTAssertEqual(line.translatedLyric, "Hello world")
        // Inline romanization comes first, then sidecar entries in document order.
        XCTAssertEqual(line.romanizations.map(\.language), ["ja-Kana", "ja-Latn", "ja-Hrkt"])
        XCTAssertEqual(line.romanLyric, "コンニチハ")
        XCTAssertEqual(line.romanizations[0].alignedWords, [])
        XCTAssertEqual(line.romanizations[1].alignedWords, ["kon", "nichiwa"])
        XCTAssertEqual(line.romanizations[2].alignedWords, ["こん", "にちは"])
        XCTAssertEqual(line.romanizations[1].words.map(\.startTime), [1000, 1500])
        // The source's single romanWord follows only the first romanization, which is line-level.
        XCTAssertEqual(line.words.map(\.romanWord), ["", ""])
        XCTAssertEqual(result.translationLanguages, ["en", "vi"])
        XCTAssertEqual(result.romanizationLanguages, ["ja-Kana", "ja-Latn", "ja-Hrkt"])
    }

    func testWordSpacingBackgroundVocalsAndDuets() throws {
        let result = try TTMLLyricsParser.parse(Self.multiLanguage)

        XCTAssertEqual(result.lines.count, 3)
        XCTAssertEqual(result.lines[1].words.map(\.word), ["We ", "talk"])
        XCTAssertTrue(result.lines[1].isDuet)
        XCTAssertEqual(result.lines[2].words.map(\.word), ["oh"])
        XCTAssertTrue(result.lines[2].isBG)
        XCTAssertTrue(result.lines[2].isDuet)
        XCTAssertEqual(result.lines[1].endTime, 5000)
        XCTAssertEqual(result.metadata.first { $0.key == "language" }?.values, ["ja"])
        XCTAssertEqual(result.metadata.first { $0.key == "timingMode" }?.values, ["Word"])
    }

    func testKeepsTimedLinesWithoutITunesKey() throws {
        let result = try TTMLLyricsParser.parse("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
          <head><metadata><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
            <translations><translation xml:lang="en"><text for="L2">Keyed</text></translation></translations>
          </iTunesMetadata></metadata></head>
          <body><div>
            <p begin="0.000" end="1.000">First</p>
            <p begin="1.000" end="2.000" itunes:key="L2">Second</p>
            <p><span begin="2.000" end="2.500">Span</span> <span begin="2.500" end="3.000">timed</span></p>
            <p>untimed</p>
          </div></body>
        </tt>
        """)

        XCTAssertEqual(result.lines.map(\.words).map { $0.map(\.word).joined() }, ["First", "Second", "Span timed"])
        XCTAssertEqual(result.lines.map(\.startTime), [0, 1000, 2000])
        XCTAssertEqual(result.lines.map(\.endTime), [1000, 2000, 3000])
        XCTAssertEqual(result.lines.map(\.translatedLyric), ["", "Keyed", ""])
    }

    func testRejectsMalformedXML() {
        XCTAssertThrowsError(try TTMLLyricsParser.parse("<tt><body><p>"))
        XCTAssertThrowsError(try TTMLLyricsParser.parse(""))
    }
}
