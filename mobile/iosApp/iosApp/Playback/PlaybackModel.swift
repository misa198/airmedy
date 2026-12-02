import Foundation
import Observation

/// Presentation state for the mini and full screen players. It renders the
/// service's snapshots and forwards user intent; it holds no queue rules.
@MainActor
@Observable
final class PlaybackModel {
    private(set) var snapshot = PlaybackSnapshot()
    /// Titles and artwork for the queue panel, loaded for the active order.
    private(set) var queueEntries: [String: QueueEntry] = [:]

    @ObservationIgnored let service: PlaybackService
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var entriesTask: Task<Void, Never>?

    init(service: PlaybackService) {
        self.service = service
        updates = Task { [weak self, service] in
            for await snapshot in await service.updates() {
                guard let self else { return }
                let queueChanged = snapshot.queue.trackIDs != self.snapshot.queue.trackIDs
                self.snapshot = snapshot
                if queueChanged { self.loadQueueEntries() }
            }
        }
    }

    func start(preferences: PlaybackPreferences) {
        preferences.onChange = { [service] settings in
            Task { await service.apply(settings) }
        }
        let settings = preferences.settings
        Task { [service, weak preferences] in
            await service.start(settings: settings) {
                Task { @MainActor in preferences?.disableNormalization() }
            }
        }
    }

    var item: PlaybackItem? { snapshot.item }
    var isPlaying: Bool { Self.showsPause(for: snapshot.status) }
    var hasItem: Bool { snapshot.item != nil }

    static func showsPause(for status: PlaybackSnapshot.Status) -> Bool {
        status == .playing || status == .preparing(startPaused: false)
    }

    // MARK: Intents

    func play(_ trackIDs: [String], startIndex: Int = 0) { Task { await service.play(trackIDs, startIndex: startIndex) } }
    func shuffle(_ trackIDs: [String]) { Task { await service.play(trackIDs, shuffled: true) } }
    func playNext(_ trackIDs: [String]) { Task { await service.playNext(trackIDs) } }
    func append(_ trackIDs: [String]) { Task { await service.append(trackIDs) } }
    func togglePlayPause() { Task { await service.togglePlayPause() } }
    @discardableResult
    func next() -> Task<String?, Never> { Task { await service.next() } }
    @discardableResult
    func previous() -> Task<String?, Never> { Task { await service.previous() } }
    func select(_ trackID: String) { Task { await service.select(trackID) } }
    func remove(_ trackID: String) { Task { await service.remove(trackID) } }
    func clearQueue() { Task { await service.clearQueue() } }
    func toggleShuffle() { Task { [shuffle = snapshot.queue.shuffle] in await service.setShuffle(!shuffle) } }
    func cycleRepeatMode() { Task { [mode = snapshot.queue.repeatMode] in await service.setRepeatMode(mode.next) } }

    func seek(to seconds: Double) {
        let trackID = snapshot.item?.trackID
        snapshot.position = seconds
        Task { await service.seek(to: seconds, trackID: trackID) }
    }

    func moveQueueTrack(from source: Int, to destination: Int, in expectedOrder: [String]) -> Bool {
        guard snapshot.queue.trackIDs == expectedOrder,
              snapshot.queue.moveTrack(from: source, to: destination) else { return false }
        let order = snapshot.queue.trackIDs
        Task { await service.reorder(order, replacing: expectedOrder) }
        return true
    }

    func libraryChanged() { Task { await service.libraryChanged() } }
    func persist() { Task { await service.persist() } }

    private func loadQueueEntries() {
        entriesTask?.cancel()
        let ids = snapshot.queue.trackIDs
        entriesTask = Task { [service] in
            let entries = await service.queueEntries(ids)
            guard !Task.isCancelled else { return }
            queueEntries = entries
        }
    }
}
