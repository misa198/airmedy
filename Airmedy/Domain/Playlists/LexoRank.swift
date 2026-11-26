import Foundation

/// Base-36 LexoRank, ported from `github.com/misa198/lexorank-go` v1.0.2 (the desktop
/// playlist ordering dependency). Rank strings such as `0|hzzzzz:` are byte-for-byte
/// compatible with desktop `playlist_tracks.position` values and sort lexicographically.
nonisolated struct LexoRank: Sendable, Hashable, CustomStringConvertible {
    private let bucket: Int
    private let decimal: LexoDecimal

    private static let zero = LexoDecimal(parsing: "0")!
    private static let eight = LexoDecimal(parsing: "8")!
    private static let minDecimal = zero
    private static let maxDecimal = LexoDecimal(parsing: "1000000")!.subtracting(LexoDecimal(parsing: "1")!)
    private static let initialMin = LexoDecimal(parsing: "100000")!
    private static let initialMax = LexoDecimal(parsing: "y00000")!
    private static let decimalDigits = 6

    private init(bucket: Int, decimal: LexoDecimal) {
        self.bucket = bucket
        self.decimal = decimal
    }

    static let min = LexoRank(bucket: 0, decimal: minDecimal)
    static let max = LexoRank(bucket: 0, decimal: maxDecimal)
    static let middle = try! min.between(max)

    /// Parses `bucket|decimal`; nil for malformed text or a bucket outside 0...2.
    init?(_ text: String) {
        let parts = text.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let bucket = Int(parts[0]), (0...2).contains(bucket),
              let decimal = LexoDecimal(parsing: String(parts[1])) else { return nil }
        self.init(bucket: bucket, decimal: decimal)
    }

    var description: String {
        var value = decimal.formatted
        if !value.contains(":") { value.append(":") }
        let radix = value.distance(from: value.startIndex, to: value.firstIndex(of: ":")!)
        if radix < Self.decimalDigits { value = String(repeating: "0", count: Self.decimalDigits - radix) + value }
        while value.last == "0" { value.removeLast() }
        return String(LexoInteger.digits[bucket]) + "|" + value
    }

    func next() -> LexoRank {
        if decimal == Self.minDecimal { return LexoRank(bucket: bucket, decimal: Self.initialMin) }
        var value = LexoDecimal(decimal.ceil()).adding(Self.eight)
        if value.compare(Self.maxDecimal) >= 0 { value = LexoDecimal.between(decimal, Self.maxDecimal) }
        return LexoRank(bucket: bucket, decimal: value)
    }

    func previous() -> LexoRank {
        if decimal == Self.maxDecimal { return LexoRank(bucket: bucket, decimal: Self.initialMax) }
        var value = LexoDecimal(decimal.floor()).subtracting(Self.eight)
        if value.compare(Self.minDecimal) <= 0 { value = LexoDecimal.between(Self.minDecimal, decimal) }
        return LexoRank(bucket: bucket, decimal: value)
    }

    /// The midpoint rank; fails for different buckets or equal ranks.
    func between(_ other: LexoRank) throws -> LexoRank {
        guard bucket == other.bucket else { throw PlaylistError.invalidRank }
        switch decimal.compare(other.decimal) {
        case 0: throw PlaylistError.invalidRank
        case 1: return LexoRank(bucket: bucket, decimal: LexoDecimal.between(other.decimal, decimal))
        default: return LexoRank(bucket: bucket, decimal: LexoDecimal.between(decimal, other.decimal))
        }
    }

    func inNextBucket() -> LexoRank { LexoRank(bucket: (bucket + 1) % 3, decimal: decimal) }
}

/// Arbitrary-precision base-36 integer; magnitude is little-endian.
private nonisolated struct LexoInteger: Hashable {
    static let base = 36
    static let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")
    static let zero = LexoInteger(sign: 0, magnitude: [0])
    static let one = LexoInteger(sign: 1, magnitude: [1])

    let sign: Int
    let magnitude: [Int]

    init(sign: Int, magnitude: [Int]) {
        var count = magnitude.count
        while count > 0, magnitude[count - 1] == 0 { count -= 1 }
        if count == 0 {
            self.sign = 0
            self.magnitude = [0]
        } else {
            self.sign = sign
            self.magnitude = Array(magnitude.prefix(count))
        }
    }

    init?(parsing text: String) {
        var characters = Array(text)
        var sign = 1
        if characters.first == "+" { characters.removeFirst() }
        else if characters.first == "-" { characters.removeFirst(); sign = -1 }
        var magnitude: [Int] = []
        for character in characters.reversed() {
            guard let digit = Self.digits.firstIndex(of: character) else { return nil }
            magnitude.append(digit)
        }
        self.init(sign: sign, magnitude: magnitude)
    }

    var isZero: Bool { sign == 0 && magnitude == [0] }
    func digit(_ index: Int) -> Int { index < magnitude.count ? magnitude[index] : 0 }

    var negated: LexoInteger { isZero ? self : LexoInteger(sign: -sign, magnitude: magnitude) }

    func adding(_ other: LexoInteger) -> LexoInteger {
        if isZero { return other }
        if other.isZero { return self }
        if sign != other.sign {
            return sign == -1 ? negated.subtracting(other).negated : subtracting(other.negated)
        }
        return LexoInteger(sign: sign, magnitude: Self.add(magnitude, other.magnitude))
    }

    func subtracting(_ other: LexoInteger) -> LexoInteger {
        if isZero { return other.negated }
        if other.isZero { return self }
        if sign != other.sign {
            return sign == -1 ? negated.adding(other).negated : adding(other.negated)
        }
        switch Self.compare(magnitude, other.magnitude) {
        case 0: return .zero
        case -1: return LexoInteger(sign: sign == -1 ? 1 : -1, magnitude: Self.subtract(other.magnitude, magnitude))
        default: return LexoInteger(sign: sign == -1 ? -1 : 1, magnitude: Self.subtract(magnitude, other.magnitude))
        }
    }

    func multiplied(by other: LexoInteger) -> LexoInteger {
        if isZero { return self }
        if other.isZero { return other }
        let resultSign = sign == other.sign ? 1 : -1
        if magnitude == [1] { return LexoInteger(sign: resultSign, magnitude: other.magnitude) }
        if other.magnitude == [1] { return LexoInteger(sign: resultSign, magnitude: magnitude) }
        var result = Array(repeating: 0, count: magnitude.count + other.magnitude.count)
        for (left, l) in magnitude.enumerated() {
            for (right, r) in other.magnitude.enumerated() {
                result[left + right] += l * r
                while result[left + right] >= Self.base {
                    result[left + right] -= Self.base
                    result[left + right + 1] += 1
                }
            }
        }
        for index in 0..<(result.count - 1) {
            while result[index] >= Self.base {
                result[index] -= Self.base
                result[index + 1] += 1
            }
        }
        return LexoInteger(sign: resultSign, magnitude: result)
    }

    func shiftedLeft(_ times: Int) -> LexoInteger {
        if times == 0 { return self }
        if times < 0 { return shiftedRight(-times) }
        return LexoInteger(sign: sign, magnitude: Array(repeating: 0, count: times) + magnitude)
    }

    func shiftedRight(_ times: Int) -> LexoInteger {
        guard magnitude.count - times > 0 else { return .zero }
        return LexoInteger(sign: sign, magnitude: Array(magnitude.dropFirst(times)))
    }

    func compare(_ other: LexoInteger) -> Int {
        switch (sign, other.sign) {
        case (-1, -1): return -Self.compare(magnitude, other.magnitude)
        case (-1, _): return -1
        case (1, 1): return Self.compare(magnitude, other.magnitude)
        case (1, _): return 1
        default: return other.sign == -1 ? 1 : other.sign == 1 ? -1 : 0
        }
    }

    var formatted: String {
        if isZero { return "0" }
        let text = String(magnitude.reversed().map { Self.digits[$0] })
        return sign == -1 ? "-" + text : text
    }

    private static func add(_ left: [Int], _ right: [Int]) -> [Int] {
        let size = Swift.max(left.count, right.count)
        var result = Array(repeating: 0, count: size)
        var carry = 0
        for index in 0..<size {
            var sum = (index < left.count ? left[index] : 0) + (index < right.count ? right[index] : 0) + carry
            carry = 0
            while sum >= base { sum -= base; carry += 1 }
            result[index] = sum
        }
        if carry > 0 { result.append(carry) }
        return result
    }

    private static func subtract(_ left: [Int], _ right: [Int]) -> [Int] {
        var sum = add(left, complement(right, digits: left.count))
        sum[sum.count - 1] = 0
        return add(sum, [1])
    }

    private static func complement(_ magnitude: [Int], digits: Int) -> [Int] {
        var result = Array(repeating: base - 1, count: digits)
        for index in 0..<Swift.min(magnitude.count, digits) { result[index] = base - 1 - magnitude[index] }
        return result
    }

    private static func compare(_ left: [Int], _ right: [Int]) -> Int {
        if left.count != right.count { return left.count < right.count ? -1 : 1 }
        for index in stride(from: left.count - 1, through: 0, by: -1) where left[index] != right[index] {
            return left[index] < right[index] ? -1 : 1
        }
        return 0
    }
}

/// Arbitrary-precision base-36 decimal; `scale` digits follow the `:` radix point.
private nonisolated struct LexoDecimal: Hashable {
    let magnitude: LexoInteger
    let scale: Int

    static let half = LexoDecimal(LexoInteger(sign: 1, magnitude: [LexoInteger.base / 2]), scale: 1)

    init(_ integer: LexoInteger, scale: Int = 0) {
        guard !integer.isZero else {
            magnitude = integer
            self.scale = 0
            return
        }
        var zeros = 0
        while zeros < scale, integer.digit(zeros) == 0 { zeros += 1 }
        magnitude = integer.shiftedRight(zeros)
        self.scale = scale - zeros
    }

    init?(parsing text: String) {
        let radixes = text.indices.filter { text[$0] == ":" }
        guard radixes.count <= 1 else { return nil }
        guard let radix = radixes.first else {
            guard let integer = LexoInteger(parsing: text) else { return nil }
            self.init(integer)
            return
        }
        var digits = text
        digits.remove(at: radix)
        guard let integer = LexoInteger(parsing: digits) else { return nil }
        self.init(integer, scale: text.distance(from: radix, to: text.endIndex) - 1)
    }

    private static func aligned(_ left: LexoDecimal, _ right: LexoDecimal) -> (LexoInteger, LexoInteger, Int) {
        let scale = Swift.max(left.scale, right.scale)
        return (left.magnitude.shiftedLeft(scale - left.scale), right.magnitude.shiftedLeft(scale - right.scale), scale)
    }

    func adding(_ other: LexoDecimal) -> LexoDecimal {
        let (left, right, scale) = Self.aligned(self, other)
        return LexoDecimal(left.adding(right), scale: scale)
    }

    func subtracting(_ other: LexoDecimal) -> LexoDecimal {
        let (left, right, scale) = Self.aligned(self, other)
        return LexoDecimal(left.subtracting(right), scale: scale)
    }

    func multiplied(by other: LexoDecimal) -> LexoDecimal {
        LexoDecimal(magnitude.multiplied(by: other.magnitude), scale: scale + other.scale)
    }

    func floor() -> LexoInteger { magnitude.shiftedRight(scale) }

    func ceil() -> LexoInteger {
        let exact = (0..<scale).allSatisfy { magnitude.digit($0) == 0 }
        return exact ? floor() : floor().adding(.one)
    }

    /// Truncates to `newScale` digits; `ceiling` adds one unit unconditionally, as upstream does.
    func setScale(_ newScale: Int, ceiling: Bool) -> LexoDecimal {
        guard newScale < scale else { return self }
        let target = Swift.max(0, newScale)
        var value = magnitude.shiftedRight(scale - target)
        if ceiling { value = value.adding(.one) }
        return LexoDecimal(value, scale: target)
    }

    func compare(_ other: LexoDecimal) -> Int {
        let (left, right, _) = Self.aligned(self, other)
        return left.compare(right)
    }

    var formatted: String {
        var text = magnitude.formatted
        guard scale > 0 else { return text }
        var head = ""
        if let first = text.first, first == "-" || first == "+" {
            head = String(first)
            text.removeFirst()
        }
        if text.count < scale + 1 { text = String(repeating: "0", count: scale + 1 - text.count) + text }
        text.insert(":", at: text.index(text.endIndex, offsetBy: -scale))
        return head + text
    }

    static func between(_ originalLeft: LexoDecimal, _ originalRight: LexoDecimal) -> LexoDecimal {
        var left = originalLeft
        var right = originalRight
        if originalLeft.scale < originalRight.scale {
            let truncated = originalRight.setScale(originalLeft.scale, ceiling: false)
            if originalLeft.compare(truncated) >= 0 { return mid(originalLeft, originalRight) }
            right = truncated
        }
        if originalLeft.scale > right.scale {
            let truncated = originalLeft.setScale(right.scale, ceiling: true)
            if truncated.compare(right) >= 0 { return mid(originalLeft, originalRight) }
            left = truncated
        }
        var scale = left.scale
        while scale > 0 {
            let nextScale = scale - 1
            let nextLeft = left.setScale(nextScale, ceiling: true)
            let nextRight = right.setScale(nextScale, ceiling: false)
            let order = nextLeft.compare(nextRight)
            if order == 0 { return check(originalLeft, originalRight, nextLeft) }
            if order > 0 { break }
            scale = nextScale
            left = nextLeft
            right = nextRight
        }
        var result = check(originalLeft, originalRight, mid(left, right))
        var resultScale = result.scale
        while resultScale > 0 {
            let nextScale = resultScale - 1
            let candidate = result.setScale(nextScale, ceiling: false)
            if originalLeft.compare(candidate) >= 0 || candidate.compare(originalRight) >= 0 { break }
            result = candidate
            resultScale = nextScale
        }
        return result
    }

    private static func mid(_ left: LexoDecimal, _ right: LexoDecimal) -> LexoDecimal {
        let value = left.adding(right).multiplied(by: half)
        let scale = Swift.max(left.scale, right.scale)
        if value.scale > scale {
            let down = value.setScale(scale, ceiling: false)
            if down.compare(left) > 0 { return down }
            let up = value.setScale(scale, ceiling: true)
            if up.compare(right) < 0 { return up }
        }
        return value
    }

    private static func check(_ lower: LexoDecimal, _ upper: LexoDecimal, _ value: LexoDecimal) -> LexoDecimal {
        lower.compare(value) >= 0 || value.compare(upper) >= 0 ? mid(lower, upper) : value
    }
}
