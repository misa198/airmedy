import Foundation

actor MacSleepInhibitor: PlaybackPower {
    private var activity: NSObjectProtocol?

    func setActive(_ active: Bool) {
        if active, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                              reason: "Airmedy is playing audio")
        } else if !active, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
}
