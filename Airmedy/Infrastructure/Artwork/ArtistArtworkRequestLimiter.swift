import Foundation
import Synchronization

nonisolated final class ArtistArtworkRequestLimiter: Sendable {
    private struct Key: Hashable {
        let pluginID: String
        let host: String
    }

    private let nextStarts = Mutex<[Key: ContinuousClock.Instant]>([:])

    func startRequest(pluginID: String, host: String, interval: Duration, deadline: ContinuousClock.Instant,
                      control: LuaCallControl, start: () -> Void) throws {
        let key = Key(pluginID: pluginID, host: host)
        while true {
            let nextStart = try nextStarts.withLock { starts -> ContinuousClock.Instant? in
                if control.isCancelled { throw CancellationError() }
                let now = ContinuousClock.now
                if now >= deadline { return now }
                if let next = starts[key], next > now {
                    return next
                }
                starts = starts.filter { $0.value > now }
                start()
                starts[key] = ContinuousClock.now + interval
                return nil
            }
            guard let nextStart else { return }
            guard nextStart < deadline else { throw ArtistArtworkPluginError("Rate limit wait exceeds HTTP timeout") }

            let wake = DispatchSemaphore(value: 0)
            control.setCancelHandler { wake.signal() }
            let remaining = (nextStart - ContinuousClock.now).components
            let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            _ = wake.wait(timeout: .now() + max(0, seconds))
            control.setCancelHandler(nil)
        }
    }
}
