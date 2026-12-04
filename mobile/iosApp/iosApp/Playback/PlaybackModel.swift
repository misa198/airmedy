import Foundation
import Observation

/// Presentation state for the mini and full screen players. It renders the
/// service's snapshots and forwards user intent; it holds no queue rules.
@MainActor
@Observable
final class PlaybackModel {
    private(set) var snapshot = PlaybackSnapshot()
    private(set) var listeningRevision = 0
    private(set) var moodRadioEligibleTrackIDs: Set<String> = []
    /// Titles and artwork for the queue panel, loaded for the active order.
    private(set) var queueEntries: [String: QueueEntry] = [:]
    /// Track IDs `queueEntries` was loaded for; a queued track outside it is still loading.
    private(set) var queueEntriesLoadedIDs: Set<String> = []

    /// When `snapshot.position` was last sampled, so lyrics can extrapolate between ticks.
    @ObservationIgnored private(set) var positionSampledAt = ContinuousClock.now
    @ObservationIgnored let service: PlaybackService
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var entriesTask: Task<Void, Never>?

    init(service: PlaybackService) {
        self.service = service
        updates = Task { [weak self, service] in
            for await snapshot in await service.updates() {
                guard let self else { return }
                let queueChanged = snapshot.queue.trackIDs != self.snapshot.queue.trackIDs
                // Other publishes repeat the last sample; restarting the clock would step lyrics back.
                if snapshot.position != self.snapshot.position || snapshot.status != self.snapshot.status
                    || snapshot.item?.trackID != self.snapshot.item?.trackID {
                    self.positionSampledAt = .now
                }
                self.snapshot = snapshot
                if listeningRevision != snapshot.listeningRevision {
                    listeningRevision = snapshot.listeningRevision
                }
                if moodRadioEligibleTrackIDs != snapshot.moodRadioEligibleTrackIDs {
                    moodRadioEligibleTrackIDs = snapshot.moodRadioEligibleTrackIDs
                }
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

    /// Seconds into the current track at `now`, advancing from the last sample while playing.
    func position(at now: ContinuousClock.Instant) -> Double {
        guard snapshot.status == .playing else { return snapshot.position }
        let elapsed = now - positionSampledAt
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let position = snapshot.position + max(0, seconds)
        return snapshot.duration > 0 ? min(position, snapshot.duration) : position
    }

    static func showsPause(for status: PlaybackSnapshot.Status) -> Bool {
        status == .playing || status == .preparing(startPaused: false)
    }

    // MARK: Intents

    func play(_ trackIDs: [String], startIndex: Int = 0) { Task { await service.play(trackIDs, startIndex: startIndex) } }
    func shuffle(_ trackIDs: [String]) { Task { await service.play(trackIDs, shuffled: true) } }
    func playNext(_ trackIDs: [String]) { Task { await service.playNext(trackIDs) } }
    func append(_ trackIDs: [String]) { Task { await service.append(trackIDs) } }
    func startMoodRadio(seedID: String) { Task { await service.startMoodRadio(seedID: seedID) } }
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
        positionSampledAt = .now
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
            queueEntriesLoadedIDs = Set(ids)
        }
    }
}
