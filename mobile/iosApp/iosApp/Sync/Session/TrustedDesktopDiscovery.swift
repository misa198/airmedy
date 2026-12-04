import CryptoKit
import Foundation
import SharedLogic

/// Short, caller-bounded DNS-SD browse for the paired desktop's `_airmedy-pair._tcp` record.
///
/// The record carries only an opaque token derived from the desktop public key, so only this
/// paired phone can recognize it. Validation of the TXT record stays in `PairingBroadcastResolver`.
@MainActor
final class TrustedDesktopDiscovery: NSObject {
    var onEndpoint: (PairingEndpoint) -> Void = { _ in }
    var onEndpointUnavailable: (PairingEndpoint) -> Void = { _ in }

    private var browser: NetServiceBrowser?
    private var desktopID: String?
    private var expectedToken = ""
    private var resolving: [String: NetService] = [:]
    private var endpointsByService: [String: PairingEndpoint] = [:]

    static let serviceType = "_airmedy-pair._tcp."

    var isActive: Bool { browser != nil }

    func start(desktop: PairedDesktop) {
        if browser != nil, desktopID == desktop.desktopId { return }
        stop()
        desktopID = desktop.desktopId
        expectedToken = discoveryToken(desktopPublicKey: Data(kotlin: desktop.publicKey))
        let browser = NetServiceBrowser()
        browser.delegate = self
        self.browser = browser
        browser.searchForServices(ofType: Self.serviceType, inDomain: "local.")
    }

    func stop() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        desktopID = nil
        expectedToken = ""
        resolving.values.forEach { $0.delegate = nil; $0.stop() }
        resolving.removeAll()
        endpointsByService.removeAll()
    }

    fileprivate func found(_ service: NetService) {
        guard browser != nil, resolving[service.name] == nil else { return }
        resolving[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    fileprivate func lost(_ service: NetService) {
        resolving.removeValue(forKey: service.name)?.stop()
        if let endpoint = endpointsByService.removeValue(forKey: service.name) { onEndpointUnavailable(endpoint) }
    }

    fileprivate func resolved(_ service: NetService) {
        resolving.removeValue(forKey: service.name)
        guard browser != nil, let txtData = service.txtRecordData() else { return }
        let txt = NetService.dictionary(fromTXTRecord: txtData)
            .compactMapValues { String(data: $0, encoding: .utf8) }
        let record = PairingBroadcastRecord(srvPort: Int32(service.port), txt: txt)
        guard let endpoint = PairingBroadcastResolver.shared.resolve(record: record, expectedToken: expectedToken) else {
            return
        }
        endpointsByService[service.name] = endpoint
        onEndpoint(endpoint)
    }

    fileprivate func failed(_ service: NetService) {
        resolving.removeValue(forKey: service.name)
    }
}

extension TrustedDesktopDiscovery: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { found(service) }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { lost(service) }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        MainActor.assumeIsolated { stop() }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { resolved(sender) }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        MainActor.assumeIsolated { failed(sender) }
    }
}

/// Derives the opaque token a paired desktop advertises instead of its UUID.
func discoveryToken(desktopPublicKey: Data) -> String {
    PairingDiscoveryToken.shared.derive(desktopPublicKey: desktopPublicKey.kotlinBytes) { input in
        Data(SHA256.hash(data: Data(kotlin: input))).kotlinBytes
    }
}
