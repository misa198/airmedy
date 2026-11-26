import Foundation

/// The stable public identity this desktop advertises to mobiles (desktop `domain.PairingIdentity`).
nonisolated struct PairingIdentity: Sendable, Equatable {
    let deviceID: String
    let publicKey: Data
}

/// A mobile device explicitly accepted by the desktop user.
nonisolated struct TrustedMobileDevice: Sendable, Equatable, Identifiable {
    var id: String { deviceID }
    let deviceID: String
    let publicKey: Data
    var displayName: String
    var platform: String
    var pairedAt: Date
    var lastSeenAt: Date
    /// Uppercase SHA-256 groups shown to the user; filled by the pairing service.
    var fingerprint = ""
    var online = false
    /// App version the mobile declared in its latest sync session; runtime only.
    var appVersion: String?
    /// Why the latest sync session was refused; the device stays trusted. Runtime only.
    var incompatibility: MobileSyncIncompatibility?
}

/// Which side must update before a trusted mobile can sync again. Never clears the pairing.
nonisolated enum MobileSyncIncompatibility: String, Sendable, Equatable {
    case mobileOutdated, desktopOutdated
}

/// What one side declares when a sync session opens. Pairing is trust only; compatibility is
/// decided per session, so updating either app never requires pairing again.
nonisolated struct MobileSyncPeerVersion: Sendable, Equatable {
    var appVersion: String
    /// Monotonic platform build number (`CFBundleVersion`, Android `versionCode`).
    var build: Int
    /// Library and playlist sync message versions this side can speak.
    var syncProtocols: ClosedRange<Int>
    /// Lowest build of the other side still accepted, used to refuse a broken release.
    var minimumPeerBuild: Int

    /// `nil` when the session may open. A mobile without a declaration predates this check.
    static func incompatibility(desktop: Self, mobile: Self?) -> MobileSyncIncompatibility? {
        guard let mobile else { return .mobileOutdated }
        if mobile.syncProtocols.upperBound < desktop.syncProtocols.lowerBound || mobile.build < desktop.minimumPeerBuild {
            return .mobileOutdated
        }
        if desktop.syncProtocols.upperBound < mobile.syncProtocols.lowerBound || desktop.build < mobile.minimumPeerBuild {
            return .desktopOutdated
        }
        return nil
    }
}

/// A verified request from an untrusted key, waiting for the desktop user's decision.
nonisolated struct PendingPairingRequest: Sendable, Equatable, Identifiable {
    var id: String { requestID }
    let requestID: String
    let mobileID: String
    let displayName: String
    let platform: String
    let fingerprint: String
}

nonisolated enum PairingDecision: String, Sendable {
    case approved, rejected, expired
}

nonisolated enum PairingError: Error, Sendable, Equatable {
    case unavailable, keyMismatch, notPending, invalidDevice, broadcastUnavailable
}

/// Validation rules shared by the pairing and sync protocols (desktop `pairing/service.go`).
nonisolated enum MobilePairingPolicy {
    static let pendingTTL: TimeInterval = 120
    static let seenTTL: TimeInterval = 600
    static let broadcastTTL: TimeInterval = 30
    static let clockSkew: TimeInterval = 300
    static let fallbackDesktopName = "Airmedy Desktop"

    /// 1…max UTF-8 bytes after trimming, without NUL, CR or LF.
    static func validDisplayValue(_ value: String, min: Int, max: Int) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = trimmed.utf8.count
        return count >= min && count <= max && !trimmed.contains(where: { "\0\r\n".contains($0) })
    }

    static func desktopName(_ hostName: String?) -> String {
        guard let hostName, validDisplayValue(hostName, min: 1, max: 64) else { return fallbackDesktopName }
        return hostName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Canonical lowercase UUID, as required for every protocol identity.
    static func isCanonicalUUID(_ value: String) -> Bool {
        guard let uuid = UUID(uuidString: value) else { return false }
        return uuid.uuidString.lowercased() == value
    }

    /// Accepts any UUID spelling (desktop `uuid.Parse`), used where the source did.
    static func isUUID(_ value: String) -> Bool { UUID(uuidString: value) != nil }

    static func withinSkew(_ issuedAtMillis: Int64, now: Date) -> Bool {
        abs(Double(Int64(now.timeIntervalSince1970 * 1000) - issuedAtMillis)) <= clockSkew * 1000
    }

    /// `XXXX-XXXX-XXXX-XXXX-XXXX-XXXX` from the first 12 bytes of SHA-256(public key).
    static func fingerprint(sha256 digest: Data) -> String {
        let hex = digest.map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: 24, by: 4).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start..<hex.index(start, offsetBy: 4)])
        }.joined(separator: "-")
    }

    static func platformLabel(_ platform: String) -> String {
        switch platform.lowercased() {
        case "android": "Android"
        case "ios": "iOS"
        case "ipados": "iPadOS"
        default: platform
        }
    }

    static func syncClientID(desktopID: String, mobileID: String) -> String {
        "airmedy-sync-\(desktopID)-\(mobileID)"
    }
}
