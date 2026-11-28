import Foundation

/// Durable listening history (desktop `domain.ListeningRepository` write side).
nonisolated protocol ListeningRepository: Sendable {
    /// Inserts the session once (by id) and adds it to the per-day track aggregates.
    func recordSession(_ session: ListeningSession) async throws
    func recordAttemptStart(_ attempt: PlaybackAttempt) async throws
    /// Finalizes once; inserts the attempt when its start write was lost.
    func finalizeAttempt(_ attempt: PlaybackAttempt) async throws
    func incrementPlayCount(trackID: String) async throws
    /// Closes attempts left open by a crash or forced quit as `stopped`.
    func recoverOpenAttempts() async throws
    /// Deletes raw sessions/attempts before `date`; daily aggregates are kept.
    func cleanupListening(before date: Date) async throws
}

/// Receives play thresholds for scrobbling. Calls must return without waiting on the network.
nonisolated protocol ScrobbleSink: Sendable {
    func nowPlaying(trackID: String)
    func scrobble(trackID: String, startedAt: Date)
}

/// Serializes listening writes off the playback path (desktop `listeningWrites` worker).
/// `submit` never blocks; a full queue drops the write with a report instead of stalling transport.
actor ListeningRecorder {
    static let queueSize = 64
    static let retentionDays = 180

    private enum Job: Sendable {
        case effect(ListeningEffect)
        case maintenance(cutoff: Date)
    }

    private let repository: any ListeningRepository
    private let sink: (any ScrobbleSink)?
    private let report: @Sendable (String) -> Void
    private let trace: (@Sendable (String) -> Void)?
    private let jobs: AsyncStream<Job>
    private nonisolated let continuation: AsyncStream<Job>.Continuation
    private var worker: Task<Void, Never>?

    init(repository: any ListeningRepository, sink: (any ScrobbleSink)? = nil,
         report: @escaping @Sendable (String) -> Void = { _ in },
         trace: (@Sendable (String) -> Void)? = nil) {
        self.repository = repository
        self.sink = sink
        self.report = report
        self.trace = trace
        (jobs, continuation) = AsyncStream<Job>.makeStream(bufferingPolicy: .bufferingOldest(Self.queueSize))
    }

    /// Starts the worker after storage opened. Recovery and retention cleanup run first,
    /// before any write from this launch.
    func start(now: Date = Date()) {
        guard worker == nil else { return }
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.retentionDays, to: now) ?? now
        enqueue(.maintenance(cutoff: cutoff))
        worker = Task { [jobs, repository, sink, report, trace] in
            for await job in jobs {
                await Self.run(job, repository: repository, sink: sink, report: report, trace: trace)
            }
        }
    }

    nonisolated func submit(_ effects: [ListeningEffect]) {
        for effect in effects { enqueue(.effect(effect)) }
    }

    /// Drains queued writes, then stops. Later submissions are dropped.
    func shutdown() async {
        continuation.finish()
        await worker?.value
        worker = nil
    }

    private nonisolated func enqueue(_ job: Job) {
        switch continuation.yield(job) {
        case .enqueued: break
        case .dropped: report("Listening history queue full; dropped a write")
        case .terminated: report("Listening history stopped; dropped a write")
        @unknown default: break
        }
    }

    private static func run(_ job: Job, repository: any ListeningRepository, sink: (any ScrobbleSink)?,
                            report: @Sendable (String) -> Void, trace: (@Sendable (String) -> Void)?) async {
        do {
            switch job {
            case .maintenance(let cutoff):
                try await repository.recoverOpenAttempts()
                try await repository.cleanupListening(before: cutoff)
            case .effect(.session(let session)):
                try await repository.recordSession(session)
            case .effect(.attemptStarted(let attempt)):
                try await repository.recordAttemptStart(attempt)
            case .effect(.attemptFinished(let attempt)):
                try await repository.finalizeAttempt(attempt)
            case .effect(.playCounted(let trackID)):
                try await repository.incrementPlayCount(trackID: trackID)
                trace?("Play counted \(trackID)")
            case .effect(.nowPlaying(let trackID)):
                trace?("Now-playing threshold \(trackID)")
                sink?.nowPlaying(trackID: trackID)
            case .effect(.scrobble(let trackID, let startedAt)):
                trace?("Scrobble threshold \(trackID)")
                sink?.scrobble(trackID: trackID, startedAt: startedAt)
            }
        } catch {
            report("Listening history write failed: \(error.localizedDescription)")
        }
    }
}
