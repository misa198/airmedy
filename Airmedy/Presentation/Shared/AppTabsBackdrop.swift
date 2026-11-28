import CoreGraphics
import Foundation
import Observation

/// Window-owned frame source, populated only while a tab lens is held.
@Observable
final class AppTabsBackdrop {
    var frame: CGRect = .zero
    var image: CGImage?
    var requestID: UUID?

    func receive(_ image: CGImage, requestID: UUID) {
        guard self.requestID == requestID else { return }
        self.image = image
    }

    func setRequested(_ requested: Bool) {
        requestID = requested ? UUID() : nil
        image = nil
    }
}
