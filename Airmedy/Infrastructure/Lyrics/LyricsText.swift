import Foundation

/// Plugin `host` text helpers (desktop `infra/lyrics/{text,ranking}.go` and the Go standard
/// library functions the host table exposes).
nonisolated enum LyricsText {
    private static let noisePatterns: [NSRegularExpression] = [
        #"\s*\(feat\.?[^)]*\)"#,
        #"\s*\[feat\.?[^\]]*\]"#,
        #"\s*\(ft\.?[^)]*\)"#,
        #"\s*\((official\s*(video|audio|lyric.*?|music video)|lyrics?|hd|4k|remaster.*?)\)"#,
        #"\s*\[(official\s*(video|audio|lyric.*?|music video)|lyrics?|hd|4k|remaster.*?)\]"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    private static let featured = try! NSRegularExpression(pattern: #"\s*[\(\[]fe?a?t\.?\s*([^\)\]]+)[\)\]]"#,
                                                           options: .caseInsensitive)

    static func normalize(_ text: String) -> String {
        var value = text
        for pattern in noisePatterns {
            value = pattern.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value),
                                                     withTemplate: "")
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Removes the first-matching featured-artist group pattern (all occurrences), like Go.
    static func cleanTitle(_ title: String) -> String {
        let range = NSRange(title.startIndex..., in: title)
        guard featured.firstMatch(in: title, range: range) != nil else { return normalize(title) }
        let clean = featured.stringByReplacingMatches(in: title, range: range, withTemplate: "")
        return normalize(clean.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Weighted title/artist/duration match; -1 rejects (title similarity < 0.7 or > 5 s apart).
    static func score(title: String, artist: String, duration: Double,
                      wantTitle: String, wantArtist: String, wantDuration: Int) -> Double {
        let titleSimilarity = similarity(normalize(title), wantTitle)
        guard titleSimilarity >= 0.7 else { return -1 }
        let difference = abs(duration - Double(wantDuration))
        guard difference <= 5 else { return -1 }
        let artistSimilarity = similarity(normalize(artist), wantArtist)
        return titleSimilarity * 0.5 + artistSimilarity * 0.3 + (1 - difference / 5) * 0.2
    }

    /// Normalized Levenshtein similarity over Unicode scalars (Go runes).
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let left = Array(a.unicodeScalars), right = Array(b.unicodeScalars)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        var previous = Array(0...right.count)
        for i in 1...left.count {
            var current = [i] + Array(repeating: 0, count: right.count)
            for j in 1...right.count {
                current[j] = left[i - 1] == right[j - 1] ? previous[j - 1]
                    : 1 + min(previous[j], current[j - 1], previous[j - 1])
            }
            previous = current
        }
        return 1 - Double(previous[right.count]) / Double(max(left.count, right.count))
    }

    /// Go `url.QueryEscape`: unreserved bytes kept, space as `+`, everything else `%XX`.
    static func queryEscape(_ bytes: some Sequence<UInt8>) -> String {
        var out = ""
        for byte in bytes {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"),
                 UInt8(ascii: "."), UInt8(ascii: "~"):
                out.unicodeScalars.append(Unicode.Scalar(byte))
            case UInt8(ascii: " "):
                out += "+"
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// HTML character references: decimal/hex numeric references and the named references
    /// providers use in lyrics. Go's `html.UnescapeString` knows every HTML5 name; names not
    /// listed here stay unchanged (documented parity gap).
    static func htmlUnescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var index = text.startIndex
        while let amp = text[index...].firstIndex(of: "&") {
            out += text[index..<amp]
            let rest = text[text.index(after: amp)...]
            if let (decoded, end) = reference(rest) {
                out += decoded
                index = end
            } else {
                out += "&"
                index = text.index(after: amp)
            }
        }
        out += text[index...]
        return out
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "ndash": "\u{2013}", "mdash": "\u{2014}", "lsquo": "\u{2018}", "rsquo": "\u{2019}",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "hellip": "\u{2026}", "middot": "\u{00B7}",
        "copy": "\u{00A9}", "reg": "\u{00AE}", "trade": "\u{2122}", "laquo": "\u{00AB}", "raquo": "\u{00BB}",
    ]

    private static func reference(_ rest: Substring) -> (String, String.Index)? {
        guard let semicolon = rest.prefix(32).firstIndex(of: ";") else { return nil }
        let name = rest[rest.startIndex..<semicolon]
        let end = rest.index(after: semicolon)
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let hex = digits.first == "x" || digits.first == "X"
            guard let value = UInt32(hex ? String(digits.dropFirst()) : String(digits), radix: hex ? 16 : 10),
                  !digits.isEmpty else { return nil }
            // Go maps NUL, surrogates and out-of-range code points to U+FFFD.
            let scalar = value == 0 ? nil : Unicode.Scalar(value)
            return (String(scalar ?? "\u{FFFD}"), end)
        }
        return entities[String(name)].map { ($0, end) }
    }
}
