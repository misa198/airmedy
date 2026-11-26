import AppKit
import Darwin
import Foundation
import Network
import SystemConfiguration
import dnssd

/// IPv4 routes for pairing, with Ethernet and Wi-Fi preferred.
nonisolated struct SystemNetworkAddresses: LocalNetworkAddresses {
    @concurrent func addresses() async -> [LocalNetworkAddress] { Self.current() }

    static func current() -> [LocalNetworkAddress] {
        var kinds: [String: LocalNetworkAddress.Kind] = [:]
        if let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for interface in interfaces {
                guard let name = SCNetworkInterfaceGetBSDName(interface) as String?,
                      let type = SCNetworkInterfaceGetInterfaceType(interface) else { continue }
                if CFEqual(type, kSCNetworkInterfaceTypeIEEE80211) { kinds[name] = .wifi }
                else if CFEqual(type, kSCNetworkInterfaceTypeEthernet) { kinds[name] = .ethernet }
            }
        }
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        var result: [LocalNetworkAddress] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard !["awdl", "llw", "gif", "stf", "anpi"].contains(where: name.hasPrefix) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
            guard !ip.hasPrefix("127.") else { continue }
            let kind = classify(ip: ip, interface: name, pointToPoint: flags & IFF_POINTOPOINT != 0, hint: kinds[name])
            result.append(LocalNetworkAddress(ip: ip, interface: name, kind: kind))
        }
        var seen = Set<String>()
        return result.sorted { rank($0.kind) < rank($1.kind) }.filter { seen.insert($0.ip).inserted }
    }

    static func classify(ip: String, interface: String, pointToPoint: Bool, hint: LocalNetworkAddress.Kind?) -> LocalNetworkAddress.Kind {
        if ip.hasPrefix("169.254.") { return .linkLocal }
        let name = interface.lowercased()
        if pointToPoint || ["utun", "tun", "tap", "ppp", "wg", "ipsec", "tailscale", "zt"].contains(where: name.hasPrefix) {
            return .vpn
        }
        return hint ?? .other
    }

    private static func rank(_ kind: LocalNetworkAddress.Kind) -> Int {
        switch kind {
        case .ethernet: 0
        case .wifi: 1
        case .other: 2
        case .vpn: 3
        case .linkLocal: 4
        }
    }
}

/// `_airmedy-pair._tcp` record for an already trusted desktop. TXT v2 carries `v`, `ip`, `port` and
/// the opaque `id` token. The instance name is fixed so it reveals neither the desktop UUID nor the
/// computer name; mDNSResponder renames it on conflict.
actor DNSServicePairingAdvertiser: PairingAdvertiser {
    private static let instanceName = "Airmedy"
    private var reference: DNSServiceRef?

    func advertise(token: String, port: Int) throws {
        stopAdvertising()
        // Keep the Bonjour announcement on an ordinary LAN route.
        guard let ip = SystemNetworkAddresses.current().first(where: { $0.kind != .vpn && $0.kind != .linkLocal })?.ip,
              (1...65_535).contains(port), !token.isEmpty else {
            throw PairingError.broadcastUnavailable
        }
        var txt = Data()
        for field in ["v=\(PairingProtocol.discoveryVersion)", "ip=\(ip)", "port=\(port)", "id=\(token)"] {
            let bytes = Data(field.utf8)
            txt.append(UInt8(bytes.count))
            txt.append(bytes)
        }
        var created: DNSServiceRef?
        let status = txt.withUnsafeBytes { buffer in
            DNSServiceRegister(&created, 0, 0, Self.instanceName, "_airmedy-pair._tcp", "local.", nil,
                               UInt16(port).bigEndian, UInt16(buffer.count), buffer.baseAddress, nil, nil)
        }
        guard status == kDNSServiceErr_NoError, let created else { throw PairingError.broadcastUnavailable }
        // The record stays registered while this daemon connection is open.
        reference = created
    }

    func stopAdvertising() {
        guard let reference else { return }
        DNSServiceRefDeallocate(reference)
        self.reference = nil
    }
}

/// Path changes from `NWPathMonitor` plus system sleep and wake. Each stream owns its monitor and
/// observers and releases them when the consumer stops iterating.
nonisolated struct SystemLocalNetworkEvents: LocalNetworkEvents {
    func events() -> AsyncStream<LocalNetworkEvent> {
        let (stream, continuation) = AsyncStream<LocalNetworkEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { _ in continuation.yield(.pathChanged) }
        monitor.start(queue: DispatchQueue(label: "airmedy.mobile-sync.network-path"))
        // NSWorkspace observers belong to the main actor.
        let power = Task { @MainActor in PowerObservers(continuation) }
        continuation.onTermination = { _ in
            monitor.cancel()
            Task { @MainActor in await power.value.stop() }
        }
        return stream
    }
}

/// Workspace sleep and wake observers, removed by `stop()` when the stream terminates.
@MainActor private final class PowerObservers {
    private var tokens: [any NSObjectProtocol]

    init(_ continuation: AsyncStream<LocalNetworkEvent>.Continuation) {
        let center = NSWorkspace.shared.notificationCenter
        tokens = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
                continuation.yield(.willSleep)
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
                continuation.yield(.didWake)
            },
        ]
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
        tokens = []
    }
}
