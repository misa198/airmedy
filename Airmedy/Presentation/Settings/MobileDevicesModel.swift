import Foundation
import Observation

/// Settings › Mobile devices state for one window. Pairing and sync services stay app-scoped;
/// this model only mirrors their snapshots and forwards user intent.
@MainActor
@Observable
final class MobileDevicesModel {
    private let pairing: PairingService
    private let sync: MobileLibrarySyncService
    private(set) var status = PairingStatus()
    private(set) var devices: [TrustedMobileDevice] = []
    private(set) var plans: [String: MobileSyncPlan] = [:]
    private(set) var loaded = false
    private(set) var refreshing = false
    private(set) var actionPending = false
    private(set) var revoking: String?
    var selectedAddress = ""
    var failure: String?

    init(pairing: PairingService, sync: MobileLibrarySyncService) {
        self.pairing = pairing
        self.sync = sync
    }

    var pairingURI: String? { status.pairingURI(host: selectedAddress) }

    func isSyncing(_ deviceID: String) -> Bool { plans[deviceID]?.isActive == true }

    func observePairing() async {
        await refresh()
        for await event in await pairing.updates() {
            if Task.isCancelled { return }
            if event == .devicesChanged || event == .statusChanged { await refresh() }
        }
    }

    func observeSync() async {
        for await plan in await sync.updates() {
            if Task.isCancelled { return }
            plans[plan.deviceID] = plan
        }
    }

    func refresh() async {
        refreshing = true
        defer { refreshing = false }
        status = await pairing.status()
        do {
            devices = try await pairing.trustedDevices()
            for device in devices {
                if let plan = try await sync.status(deviceID: device.deviceID) { plans[device.deviceID] = plan }
            }
        } catch {
            failure = error.localizedDescription
        }
        if !status.addresses.contains(where: { $0.ip == selectedAddress }) {
            selectedAddress = status.addresses.first?.ip ?? ""
        }
        loaded = true
    }

    func retry() { perform { try await $0.pairing.retry() } }
    func startBroadcast() { perform { try await $0.pairing.startBroadcast() } }
    func stopBroadcast() { perform { await $0.pairing.stopBroadcast() } }

    func revoke(_ deviceID: String) {
        guard revoking == nil, !isSyncing(deviceID) else { return }
        revoking = deviceID
        Task {
            do { try await pairing.revoke(deviceID: deviceID) } catch { failure = error.localizedDescription }
            revoking = nil
            await refresh()
        }
    }

    private func perform(_ action: @escaping (MobileDevicesModel) async throws -> Void) {
        guard !actionPending else { return }
        actionPending = true
        Task {
            do { try await action(self) } catch { failure = error.localizedDescription }
            actionPending = false
            await refresh()
        }
    }
}

/// Answers verified pairing requests from any window; only the newest request is shown.
@MainActor
@Observable
final class PairingPromptModel {
    private let pairing: PairingService
    private(set) var responding = false
    var request: PendingPairingRequest?

    init(pairing: PairingService) { self.pairing = pairing }

    func observe() async {
        request = await pairing.pendingRequests().last
        for await event in await pairing.updates() {
            if Task.isCancelled { return }
            switch event {
            case .request(let pending): request = pending
            case .requestResolved(let id) where request?.requestID == id: request = nil
            default: break
            }
        }
    }

    func respond(_ accepted: Bool) {
        guard let request, !responding else { return }
        responding = true
        Task {
            do { try await pairing.respond(requestID: request.requestID, accepted: accepted) } catch {
                // An expired request was already answered by the desktop.
            }
            if self.request?.requestID == request.requestID { self.request = nil }
            responding = false
        }
    }
}
