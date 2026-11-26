/// JavaScript string semantics the lyrics parsers depend on (`\s`, `trim()`, `parseInt`).
nonisolated enum LyricsParsingText {
    /// ECMAScript WhiteSpace and LineTerminator code points (`\s` and `String.prototype.trim`).
    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            true
        default:
            false
        }
    }

    static func trim(_ text: some StringProtocol) -> String {
        trimEnd(trimStart(text))
    }

    static func trimStart(_ text: some StringProtocol) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.drop(while: isWhitespace)))
    }

    static func trimEnd(_ text: some StringProtocol) -> String {
        var scalars = Array(text.unicodeScalars)
        while let last = scalars.last, isWhitespace(last) { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    static func isBlank(_ text: some StringProtocol) -> Bool {
        text.unicodeScalars.allSatisfy(isWhitespace)
    }

    /// `text.replace(/\s+/g, " ")`, optionally trimmed.
    static func collapsingWhitespace(_ text: String, trim shouldTrim: Bool) -> String {
        var out = String.UnicodeScalarView()
        var inRun = false
        for scalar in text.unicodeScalars {
            if isWhitespace(scalar) {
                if !inRun { out.append(" ") }
                inRun = true
            } else {
                out.append(scalar)
                inRun = false
            }
        }
        let collapsed = String(out)
        return shouldTrim ? trim(collapsed) : collapsed
    }

    /// `parseInt(text, 10)`: leading whitespace, optional sign, then the leading decimal digits.
    static func parseInt(_ text: String) -> Int? {
        var scalars = Substring(trimStart(text)).unicodeScalars[...]
        var sign = 1
        if let first = scalars.first, first == "-" || first == "+" {
            sign = first == "-" ? -1 : 1
            scalars = scalars.dropFirst()
        }
        let digits = scalars.prefix { ("0"..."9").contains($0) }
        guard !digits.isEmpty, let value = Int(String(String.UnicodeScalarView(digits))) else { return nil }
        return sign * value
    }
}
