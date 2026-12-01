import CryptoKit
import Foundation
import SharedLogic

extension Data {
    init(kotlin bytes: KotlinByteArray) {
        self = IosBytes.shared.toData(bytes: bytes) as Data
    }

    var kotlinBytes: KotlinByteArray {
        IosBytes.shared.toByteArray(data: self)
    }

    var sha256Hex: String {
        SHA256.hash(data: self).hexString
    }

    /// Unpadded base64url, the encoding every sync wire field uses.
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL value: String) {
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        self.init(base64Encoded: base64)
    }
}

extension Digest {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

/// Wall-clock milliseconds, the unit of every signed `issued_at`.
func currentMillis() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded())
}

/// Throws a shared failure so the Kotlin coordinator receives the original exception type.
func libraryPullError(_ failure: any LibrarySyncFailure) -> Error {
    LibrarySyncPullException(failure: failure).asError()
}

final class SystemClock: NSObject, PairingClock, LibrarySyncClock, PlaylistReconciliationClock {
    func nowMillis() -> Int64 { currentMillis() }
}

final class UUIDGenerator: NSObject, PairingIdGenerator {
    func doNewId() -> String { UUID().uuidString.lowercased() }
}
