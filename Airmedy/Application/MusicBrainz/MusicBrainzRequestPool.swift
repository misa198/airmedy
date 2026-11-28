import Foundation

nonisolated struct MusicBrainzHTTPResponse: Sendable {
    let status: Int
    let body: Data
    var retryAfter: String?

    fileprivate var shouldRetry: Bool { status == 429 || status == 503 }
}

nonisolated protocol MusicBrainzTransport: Sendable {
    func send(_ url: URL) async throws -> MusicBrainzHTTPResponse
}

nonisolated struct MusicBrainzClock: Sendable {
    let now: @Sendable () -> Duration
    let sleep: @Sendable (Duration) async throws -> Void

    static var continuous: Self {
        let origin = ContinuousClock.now
        return Self(now: { origin.duration(to: .now) }, sleep: { try await Task.sleep(for: $0) })
    }
}

actor MusicBrainzRequestPool {
    private struct Job {
        let url: URL
        let continuation: CheckedContinuation<MusicBrainzHTTPResponse, any Error>
    }

    private let transport: any MusicBrainzTransport
    private let clock: MusicBrainzClock
    private let date: @Sendable () -> Date
    private var queue: [Job] = []
    private var worker: Task<Void, Never>?
    private var nextStart = Duration.zero
    private var closed = false

    init(transport: any MusicBrainzTransport, clock: MusicBrainzClock, date: @escaping @Sendable () -> Date) {
        self.transport = transport
        self.clock = clock
        self.date = date
    }

    func send(_ url: URL) async throws -> MusicBrainzHTTPResponse {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return try await withCheckedThrowingContinuation { continuation in
            queue.append(Job(url: url, continuation: continuation))
            if worker == nil { worker = Task { await drain() } }
        }
    }

    func shutdown() async {
        closed = true
        worker?.cancel()
        for job in queue { job.continuation.resume(throwing: CancellationError()) }
        queue.removeAll()
        await worker?.value
    }

    private func drain() async {
        while !queue.isEmpty, !closed {
            let job = queue.removeFirst()
            do {
                var response = try await sendAttempt(job.url)
                if response.shouldRetry { response = try await sendAttempt(job.url) }
                job.continuation.resume(returning: response)
            } catch {
                job.continuation.resume(throwing: error)
            }
        }
        worker = nil
    }

    private func sendAttempt(_ url: URL) async throws -> MusicBrainzHTTPResponse {
        let delay = nextStart - clock.now()
        if delay > .zero { try await clock.sleep(delay) }
        try Task.checkCancellation()
        nextStart = clock.now() + .milliseconds(1100)
        let response = try await transport.send(url)
        try Task.checkCancellation()
        if response.shouldRetry, let delay = retryDelay(response.retryAfter) {
            nextStart = max(nextStart, clock.now() + delay)
        }
        return response
    }

    private func retryDelay(_ value: String?) -> Duration? {
        guard let value else { return nil }
        let header = value.trimmingCharacters(in: .whitespaces)
        if let seconds = Int64(header), seconds >= 0 { return .seconds(seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: header).map { .seconds(max(0, $0.timeIntervalSince(date()))) }
    }
}
