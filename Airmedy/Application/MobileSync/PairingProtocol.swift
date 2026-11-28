import Foundation

/// Mobile pairing protocol v2. Same wire shape as the desktop v1 (`internal/app/pairing/protocol.go`), but
/// every versioned identifier is bumped so v1 apps cannot pair with v2 apps. JSON is never
/// signed directly: each field is appended to a domain-separated binary stream.
nonisolated enum PairingProtocol {
    static let version = 2
    static let requestType = "pair.request"
    static let responseType = "pair.response"
    static let maxPayload = 16 * 1024
    private static let requestContext = "airmedy.mobile-pairing.request.v2"
    private static let responseContext = "airmedy.mobile-pairing.response.v2"

    struct Request: Sendable, Equatable {
        var requestID: String
        var desktopID: String
        var desktopPublicKey: String
        var mobileID: String
        var mobileName: String
        var mobilePlatform: String
        var mobilePublicKey: String
        var nonce: String
        var issuedAt: Int64
        var signature: String
    }

    static func requestTopic(desktopID: String) -> String { "airmedy/pairing/v2/\(desktopID)/request" }
    static func responseTopic(desktopID: String, mobileID: String) -> String {
        "airmedy/pairing/v2/\(desktopID)/response/\(mobileID)"
    }

    static func decodeRequest(_ data: Data) -> Request? {
        guard let json = SyncJSONObject(data, maxBytes: maxPayload),
              json.int("version") == Int64(version), json.string("type") == requestType,
              let requestID = json.string("request_id"), let desktopID = json.string("desktop_id"),
              let desktopKey = json.string("desktop_public_key"), let mobileID = json.string("mobile_id"),
              let name = json.string("mobile_name"), let platform = json.string("mobile_platform"),
              let mobileKey = json.string("mobile_public_key"), let nonce = json.string("nonce"),
              let issuedAt = json.int("issued_at"), let signature = json.string("signature") else { return nil }
        return Request(requestID: requestID, desktopID: desktopID, desktopPublicKey: desktopKey, mobileID: mobileID,
                       mobileName: name, mobilePlatform: platform, mobilePublicKey: mobileKey, nonce: nonce,
                       issuedAt: issuedAt, signature: signature)
    }

    static func requestSigningInput(_ request: Request) -> Data? {
        guard let desktopKey = Base64URL.decode(request.desktopPublicKey, length: 32),
              let mobileKey = Base64URL.decode(request.mobilePublicKey, length: 32),
              let nonce = Base64URL.decode(request.nonce, length: 32) else { return nil }
        var stream = SigningStream()
        stream.string(requestContext)
        stream.byte(UInt8(version))
        stream.string(requestType)
        stream.string(request.requestID)
        stream.string(request.desktopID)
        stream.bytes(desktopKey)
        stream.string(request.mobileID)
        stream.string(request.mobileName)
        stream.string(request.mobilePlatform)
        stream.bytes(mobileKey)
        stream.bytes(nonce)
        stream.int64(request.issuedAt)
        return stream.data
    }

    static func responseSigningInput(requestID: String, decision: PairingDecision, desktopID: String,
                                     desktopPublicKey: Data, request: Request, desktopNonce: Data,
                                     issuedAt: Int64) -> Data? {
        guard let mobileKey = Base64URL.decode(request.mobilePublicKey, length: 32),
              let requestNonce = Base64URL.decode(request.nonce, length: 32), desktopNonce.count == 32 else { return nil }
        var stream = SigningStream()
        stream.string(responseContext)
        stream.byte(UInt8(version))
        stream.string(responseType)
        stream.string(requestID)
        stream.string(decision.rawValue)
        stream.string(desktopID)
        stream.bytes(desktopPublicKey)
        stream.string(request.mobileID)
        stream.bytes(mobileKey)
        stream.bytes(requestNonce)
        stream.bytes(desktopNonce)
        stream.int64(issuedAt)
        return stream.data
    }

    static func encodeResponse(requestID: String, decision: PairingDecision, desktopID: String,
                               desktopNonce: Data, issuedAt: Int64, signature: Data) -> Data {
        SyncJSON.object([
            ("version", .int(version)), ("type", .string(responseType)), ("request_id", .string(requestID)),
            ("decision", .string(decision.rawValue)), ("desktop_id", .string(desktopID)),
            ("desktop_nonce", .string(Base64URL.encode(desktopNonce))), ("issued_at", .int(issuedAt)),
            ("signature", .string(Base64URL.encode(signature))),
        ]).data
    }

    /// `_airmedy-pair._tcp` TXT record version.
    static let discoveryVersion = 2
    private static let discoveryContext = "airmedy-discovery-v1"

    /// Opaque LAN identifier of a desktop: only devices that hold its public key (from the QR) can
    /// match it, and observers on the LAN never see the desktop UUID.
    /// `base64url(SHA-256("airmedy-discovery-v1" ‖ publicKey)[0..<16])`.
    static func discoveryToken(publicKey: Data, sha256: (Data) -> Data) -> String {
        Base64URL.encode(sha256(Data(discoveryContext.utf8) + publicKey).prefix(16))
    }

    /// `airmedy://pair/v2?...` with one selected LAN IPv4 address.
    static func discoveryURI(host: String, port: Int, desktopID: String, desktopName: String, publicKey: Data) -> String {
        var components = URLComponents()
        components.scheme = "airmedy"
        components.host = "pair"
        components.path = "/v2"
        components.queryItems = [
            URLQueryItem(name: "host", value: host), URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "desktop_id", value: desktopID), URLQueryItem(name: "desktop_name", value: desktopName),
            URLQueryItem(name: "public_key", value: Base64URL.encode(publicKey)),
        ]
        // URLComponents leaves `+` literal in queries; percent-encode it like URLSearchParams.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.string ?? ""
    }

    private struct SigningStream {
        var data = Data()
        mutating func byte(_ value: UInt8) { data.append(value) }
        mutating func bytes(_ value: Data) {
            let length = UInt16(clamping: value.count)
            data.append(UInt8(length >> 8))
            data.append(UInt8(length & 0xFF))
            data.append(value.prefix(Int(length)))
        }
        mutating func string(_ value: String) { bytes(Data(value.utf8)) }
        mutating func int64(_ value: Int64) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
    }
}
