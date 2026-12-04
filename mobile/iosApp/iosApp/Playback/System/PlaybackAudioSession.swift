import AVFoundation

enum AudioSessionEvent: Sendable {
    /// Another app, a call or an alarm took the audio session; the system stopped the engine.
    case interruptionBegan
    /// The interruption ended; `shouldResume` is the system's hint to continue playback.
    case interruptionEnded(shouldResume: Bool)
    /// The route playback used went away, such as unplugged headphones or a
    /// Bluetooth device out of range. Playback pauses instead of moving to the speaker.
    case outputLost
    /// The media server restarted; every engine and node must be rebuilt.
    case mediaServicesReset
}

/// The app's `AVAudioSession` for music playback.
///
/// It uses the playback category with the long-form audio policy, so audio
/// continues in the background, respects the Silent switch only through the
/// system volume, and can be routed to AirPlay 2 speakers. Session notifications
/// are forwarded to the playback service, which owns the transport.
final class PlaybackAudioSession: @unchecked Sendable {
    private let session = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []
    private var configured = false
    private let lock = NSLock()

    init(onEvent: @escaping @Sendable (AudioSessionEvent) -> Void) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session,
                                            queue: nil) { notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                onEvent(.interruptionBegan)
            case .ended:
                let options = (notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                    .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
                onEvent(.interruptionEnded(shouldResume: options.contains(.shouldResume)))
            @unknown default:
                break
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session,
                                            queue: nil) { notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            onEvent(.outputLost)
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: session, queue: nil) { [weak self] _ in
            self?.lock.withLock { self?.configured = false }
            onEvent(.mediaServicesReset)
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Configures and activates the session. Call before starting the engine.
    func activate() -> Bool {
        do {
            try lock.withLock {
                if !configured {
                    try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
                    configured = true
                }
            }
            try session.setActive(true)
            return true
        } catch {
            Log.playback.error("Audio session activation failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Releases the session so other apps can resume their audio.
    func deactivate() {
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            Log.playback.notice("Audio session deactivation failed: \(error.localizedDescription)")
        }
    }
}
