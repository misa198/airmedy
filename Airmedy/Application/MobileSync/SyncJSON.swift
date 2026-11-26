import Foundation

/// Ordered JSON for signed mobile-sync messages. Both peers sign compact JSON, so a
/// verifier must reproduce the signer's exact bytes. Field order follows the protocol
/// structs and escaping matches kotlinx.serialization (the mobile peer): only `"`, `\`
/// and C0 controls are escaped; `/` and non-ASCII stay literal.
nonisolated indirect enum SyncJSON: Sendable, Equatable {
    case object([(String, SyncJSON)])
    case array([SyncJSON])
    case string(String)
    case int(Int64)
    case bool(Bool)
    case null
    /// A fragment already encoded by a trusted adapter (for example SQLite `json_object`).
    case raw(String)

    static func == (lhs: SyncJSON, rhs: SyncJSON) -> Bool { lhs.encoded == rhs.encoded }

    static func int(_ value: Int) -> SyncJSON { .int(Int64(value)) }

    var encoded: String {
        var output = ""
        write(to: &output)
        return output
    }

    var data: Data { Data(encoded.utf8) }

    func write(to output: inout String) {
        switch self {
        case .object(let fields):
            output.append("{")
            for (index, (key, value)) in fields.enumerated() {
                if index > 0 { output.append(",") }
                Self.writeString(key, to: &output)
                output.append(":")
                value.write(to: &output)
            }
            output.append("}")
        case .array(let values):
            output.append("[")
            for (index, value) in values.enumerated() {
                if index > 0 { output.append(",") }
                value.write(to: &output)
            }
            output.append("]")
        case .string(let value): Self.writeString(value, to: &output)
        case .int(let value): output.append(String(value))
        case .bool(let value): output.append(value ? "true" : "false")
        case .null: output.append("null")
        case .raw(let value): output.append(value)
        }
    }

    private static func writeString(_ value: String, to output: inout String) {
        output.append("\"")
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": output.append("\\\"")
            case "\\": output.append("\\\\")
            case "\n": output.append("\\n")
            case "\r": output.append("\\r")
            case "\t": output.append("\\t")
            case "\u{08}": output.append("\\b")
            case "\u{0C}": output.append("\\f")
            default:
                if scalar.value < 0x20 {
                    output.append(String(format: "\\u%04x", scalar.value))
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output.append("\"")
    }
}

/// Strict, typed reads from an untrusted JSON object. Booleans and numbers are
/// distinguished, fractional numbers are rejected where integers are required, and
/// `unknownKeys` lets a decoder refuse fields it would otherwise drop from a signature.
nonisolated struct SyncJSONObject: @unchecked Sendable {
    // Holds only immutable Foundation property-list values produced by JSONSerialization.
    private let values: [String: Any]

    init?(_ data: Data, maxBytes: Int = 1 << 20) {
        guard data.count <= maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let values = object as? [String: Any] else { return nil }
        self.values = values
    }

    private init(values: [String: Any]) { self.values = values }

    var keys: Set<String> { Set(values.keys) }

    func has(_ key: String) -> Bool { values[key] != nil && !(values[key] is NSNull) }

    func string(_ key: String) -> String? { values[key] as? String }

    func int(_ key: String) -> Int64? {
        guard let number = values[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) < 9.0e15 else { return nil }
        return number.int64Value
    }

    func bool(_ key: String) -> Bool? {
        guard let number = values[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    func object(_ key: String) -> SyncJSONObject? {
        (values[key] as? [String: Any]).map(SyncJSONObject.init(values:))
    }

    /// Missing and `null` arrays are both empty, as Go encoded nil slices as null.
    func objects(_ key: String) -> [SyncJSONObject]? {
        if values[key] == nil || values[key] is NSNull { return [] }
        guard let array = values[key] as? [Any] else { return nil }
        var result: [SyncJSONObject] = []
        for item in array {
            guard let object = item as? [String: Any] else { return nil }
            result.append(SyncJSONObject(values: object))
        }
        return result
    }

    func strings(_ key: String) -> [String]? {
        if values[key] == nil || values[key] is NSNull { return [] }
        guard let array = values[key] as? [Any] else { return nil }
        var result: [String] = []
        for item in array {
            guard let text = item as? String else { return nil }
            result.append(text)
        }
        return result
    }
}

nonisolated enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Unpadded base64url only; `length` rejects keys, nonces and signatures of the wrong size.
    static func decode(_ text: String, length: Int? = nil) -> Data? {
        guard !text.contains("="), !text.contains("+"), !text.contains("/") else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        guard remainder != 1 else { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: base64), encode(data) == text else { return nil }
        if let length, data.count != length { return nil }
        return data
    }
}

nonisolated enum HexDigest {
    static func string(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
