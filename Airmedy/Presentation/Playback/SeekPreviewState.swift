/// Seek-bar drag state shared by the footer and fullscreen sliders: dragging only
/// previews; one seek is sent on release, for the track the gesture started on.
/// A track change (including a crossfade the seek triggered) cancels the preview,
/// so the bar returns to the new track's start and the rest of the gesture is ignored.
struct SeekPreviewState {
    private(set) var position: Double?
    private(set) var requestID = 0
    private var dragging = false
    private var trackID: String?
    private var pending = false

    mutating func begin(trackID: String?) {
        requestID &+= 1
        pending = false
        dragging = true
        self.trackID = trackID
    }

    mutating func preview(_ seconds: Double, trackID: String?) {
        guard seconds.isFinite, !dragging || self.trackID == trackID else { return }
        if !dragging {
            requestID &+= 1
            pending = false
            self.trackID = trackID
        }
        position = seconds
    }

    mutating func finish(trackID: String?) -> Double? {
        guard !pending else { return nil }
        let target = (!dragging || self.trackID == trackID) ? position : nil
        dragging = false
        guard trackID != nil, let target else {
            cancelPreview()
            return nil
        }
        pending = true
        return target
    }

    mutating func acknowledge(position: Double, trackID: String?) {
        guard pending, self.trackID == trackID, position == self.position else { return }
        cancelPreview()
    }

    mutating func failed(requestID: Int) {
        guard self.requestID == requestID else { return }
        cancelPreview()
    }

    mutating func cancelPreview() {
        position = nil
        pending = false
        requestID &+= 1
    }
}
