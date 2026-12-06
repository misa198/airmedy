import AVFoundation

/// How far audible output trails the render clock on the current route.
///
/// Decks count position in frames pulled by the render callback. On the built-in
/// speaker and wired outputs those frames are heard within a few milliseconds, so
/// the render clock is used as is. Wireless routes buffer audio after rendering:
/// AirPlay holds about two seconds and Bluetooth a few hundred milliseconds. Timed
/// lyrics and the displayed time then run ahead of what the listener hears, so
/// only those routes get a compensation.
nonisolated enum OutputLatency {
    /// Below this the delay is imperceptible next to lyric timing and is ignored.
    static let minimumCompensation: TimeInterval = 0.1

    private static let wirelessPorts: Set<AVAudioSession.Port> = [
        .airPlay, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP,
    ]

    /// Seconds between rendering a frame and hearing it, or 0 when the route
    /// includes a wired or built-in output or the delay is negligible.
    static func compensation(outputLatency: TimeInterval, ioBufferDuration: TimeInterval,
                             outputs: [AVAudioSession.Port]) -> TimeInterval {
        guard !outputs.isEmpty, outputs.allSatisfy(wirelessPorts.contains),
              outputLatency.isFinite, outputLatency >= minimumCompensation else { return 0 }
        let buffer = ioBufferDuration.isFinite ? max(ioBufferDuration, 0) : 0
        return outputLatency + buffer
    }

    /// The compensation for the shared audio session's current route.
    static func current() -> TimeInterval {
        let session = AVAudioSession.sharedInstance()
        return compensation(outputLatency: session.outputLatency, ioBufferDuration: session.ioBufferDuration,
                            outputs: session.currentRoute.outputs.map(\.portType))
    }
}
