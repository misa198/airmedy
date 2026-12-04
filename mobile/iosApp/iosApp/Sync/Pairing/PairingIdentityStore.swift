import CryptoKit
import Foundation
import Security
import SharedLogic
import UIKit

/// The phone's Ed25519 pairing identity and its trusted-desktop binding.
///
/// The private key and mobile UUID live in the Keychain (this device only, so a restored
/// backup must pair again). The desktop binding, its last verified route and the last sync time
/// are not secret and live in `UserDefaults`. Signing and validation rules stay in `SharedLogic`.
final class PairingIdentityStore: NSObject, PairingIdentityProvider, PairingBindingPersistence, DesktopRouteStore,
    @unchecked Sendable {
    private let defaults: UserDefaults
    private let keychainService: String
    private let deviceName: String
    private let platform: String
    private let lock = NSLock()
    private var cachedKey: Curve25519.Signing.PrivateKey?
    private var cachedMobileID: String?

    @MainActor
    init(defaults: UserDefaults = .standard, keychainService: String = PairingIdentityStore.defaultKeychainService) {
        self.defaults = defaults
        self.keychainService = keychainService
        let device = UIDevice.current
        deviceName = currentPairingDeviceName()
        platform = device.userInterfaceIdiom == .pad ? MobilePlatform.shared.IPadOS : MobilePlatform.shared.IOS
    }

    static let defaultKeychainService = (Bundle.main.bundleIdentifier ?? "me.misa198.airmedy") + ".mobile-pairing"

    // MARK: PairingIdentityProvider

    func identity() async throws -> MobileIdentity {
        let (key, id) = try loadOrCreateIdentity()
        return MobileIdentity(id: id, name: deviceName, platform: platform,
                              publicKey: key.publicKey.rawRepresentation.kotlinBytes)
    }

    func randomBytes(size: Int32) async throws -> KotlinByteArray {
        var bytes = Data(count: Int(size))
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, Int(size), $0.baseAddress!) }
        guard status == errSecSuccess else { throw PairingIdentityError.randomUnavailable }
        return bytes.kotlinBytes
    }

    func sign(input: KotlinByteArray) async throws -> KotlinByteArray {
        try sign(Data(kotlin: input)).kotlinBytes
    }

    func verify(publicKey: KotlinByteArray, input: KotlinByteArray, signature: KotlinByteArray) async throws -> KotlinBoolean {
        KotlinBoolean(bool: verify(publicKey: Data(kotlin: publicKey), input: Data(kotlin: input),
                                   signature: Data(kotlin: signature)))
    }

    /// Swift-side signing for HTTP requests, which sign outside the shared coordinators.
    func sign(_ input: Data) throws -> Data {
        try loadOrCreateIdentity().key.signature(for: input)
    }

    func verify(publicKey: Data, input: Data, signature: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: input)
    }

    func mobileID() throws -> String { try loadOrCreateIdentity().id }

    // MARK: PairingBindingPersistence

    func load() -> PairedDesktop? {
        guard let id = defaults.string(forKey: Keys.desktopID),
              let name = defaults.string(forKey: Keys.desktopName),
              let key = defaults.data(forKey: Keys.desktopPublicKey) else { return nil }
        let port = defaults.object(forKey: Keys.desktopPort) as? Int
        return PairedDesktop(desktopId: id, displayName: name, publicKey: key.kotlinBytes,
                             host: defaults.string(forKey: Keys.desktopHost),
                             port: port.map { KotlinInt(int: Int32($0)) })
    }

    func save(desktop: PairedDesktop) {
        defaults.set(desktop.desktopId, forKey: Keys.desktopID)
        defaults.set(desktop.displayName, forKey: Keys.desktopName)
        defaults.set(Data(kotlin: desktop.publicKey), forKey: Keys.desktopPublicKey)
        if let host = desktop.host { defaults.set(host, forKey: Keys.desktopHost) }
        if let port = desktop.port { defaults.set(port.intValue, forKey: Keys.desktopPort) }
    }

    func clear() {
        [Keys.desktopID, Keys.desktopName, Keys.desktopPublicKey, Keys.desktopHost, Keys.desktopPort,
         Keys.routeDesktopID, Keys.routeHost, Keys.routePort, Keys.lastSyncedAt].forEach(defaults.removeObject(forKey:))
    }

    // MARK: DesktopRouteStore

    /// Kept apart from the QR route, which stays the fallback; scoped to the desktop that accepted it.
    func lastVerifiedRoute(desktopId: String) async throws -> PairingEndpoint? {
        guard defaults.string(forKey: Keys.routeDesktopID) == desktopId,
              let host = defaults.string(forKey: Keys.routeHost),
              let port = defaults.object(forKey: Keys.routePort) as? Int, (1...65535).contains(port) else { return nil }
        return PairingEndpoint(host: host, port: Int32(port))
    }

    func saveVerifiedRoute(desktopId: String, endpoint: PairingEndpoint) async throws {
        defaults.set(desktopId, forKey: Keys.routeDesktopID)
        defaults.set(endpoint.host, forKey: Keys.routeHost)
        defaults.set(Int(endpoint.port), forKey: Keys.routePort)
    }

    // MARK: Sync bookkeeping

    var lastSyncedAt: Date? {
        (defaults.object(forKey: Keys.lastSyncedAt) as? Double).map(Date.init(timeIntervalSince1970:))
    }

    func markSyncCompleted(at date: Date = Date()) {
        defaults.set(date.timeIntervalSince1970, forKey: Keys.lastSyncedAt)
    }

    // MARK: Keychain

    private func loadOrCreateIdentity() throws -> (key: Curve25519.Signing.PrivateKey, id: String) {
        lock.lock()
        defer { lock.unlock() }
        if let key = cachedKey, let id = cachedMobileID { return (key, id) }
        let key: Curve25519.Signing.PrivateKey
        if let seed = try readKeychain(account: Accounts.privateKey) {
            key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        } else {
            key = Curve25519.Signing.PrivateKey()
            try writeKeychain(key.rawRepresentation, account: Accounts.privateKey)
        }
        let id: String
        if let stored = try readKeychain(account: Accounts.mobileID).flatMap({ String(data: $0, encoding: .utf8) }) {
            id = stored
        } else {
            id = UUID().uuidString.lowercased()
            try writeKeychain(Data(id.utf8), account: Accounts.mobileID)
        }
        cachedKey = key
        cachedMobileID = id
        return (key, id)
    }

    private func readKeychain(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw PairingIdentityError.keychain(status)
        }
    }

    private func writeKeychain(_ data: Data, account: String) throws {
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw PairingIdentityError.keychain(status) }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: account]
    }

    private enum Accounts {
        static let privateKey = "mobile-ed25519"
        static let mobileID = "mobile-id"
    }

    private enum Keys {
        static let desktopID = "pairing.desktop_id"
        static let desktopName = "pairing.desktop_name"
        static let desktopPublicKey = "pairing.desktop_public_key"
        static let desktopHost = "pairing.desktop_host"
        static let desktopPort = "pairing.desktop_port"
        static let routeDesktopID = "pairing.verified_route_desktop_id"
        static let routeHost = "pairing.verified_route_host"
        static let routePort = "pairing.verified_route_port"
        static let lastSyncedAt = "pairing.last_synced_at"
    }
}

enum PairingIdentityError: Error {
    case randomUnavailable
    case keychain(OSStatus)
}

/// The user-visible device name, falling back to the model. Pairing requires 1–64 UTF-8 bytes
/// without NUL, CR or LF, so the name is cleaned and truncated on a character boundary.
func pairingDeviceName(_ name: String?, model: String?) -> String {
    func clean(_ value: String?) -> String {
        (value ?? "").filter { $0 != "\u{0}" && $0 != "\r" && $0 != "\n" && $0 != "\r\n" }
            .trimmingCharacters(in: .whitespaces)
    }
    var source = clean(name)
    if source.isEmpty { source = clean(model) }
    if source.isEmpty { source = "iOS device" }
    var result = ""
    var bytes = 0
    for character in source {
        let size = String(character).utf8.count
        if bytes + size > 64 { break }
        result.append(character)
        bytes += size
    }
    let trimmed = result.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? "iOS device" : trimmed
}
