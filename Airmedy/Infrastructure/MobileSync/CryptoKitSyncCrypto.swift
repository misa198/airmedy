import CryptoKit
import Foundation
import Security

/// Ed25519 (Curve25519 signing) with raw 32-byte keys, as on desktop and Android.
nonisolated struct CryptoKitSyncCrypto: SyncCrypto {
    func generatePrivateKey() -> Data { Curve25519.Signing.PrivateKey().rawRepresentation }

    func publicKey(for privateKey: Data) throws -> Data {
        try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey).publicKey.rawRepresentation
    }

    func sign(_ message: Data, privateKey: Data) throws -> Data {
        try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey).signature(for: message)
    }

    func verify(_ signature: Data, message: Data, publicKey: Data) -> Bool {
        guard signature.count == 64, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: message)
    }

    func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "System random generator failed")
        return Data(bytes)
    }
}

