import Foundation

/// Copied from macOS `LyricsLineSpring.swift`; keep the two aligned.
///
/// Critically damped follow motion: unit mass, stiffness 100, damping 20.
///
/// The spring aims slightly past zero and stops when it reaches zero, so rows arrive with some speed
/// instead of crawling through the last few pixels of the asymptotic tail. Arrival never rebounds.
struct LyricsLineSpring {
    /// Fraction of the displacement, capped in points, by which the virtual target lies past zero.
    static let arrivalBias = 0.04
    static let maximumArrivalBias = 3.0

    struct Pose {
        var position: Double
        var velocity: Double

        func sample(after seconds: Double) -> Self {
            let decay = exp(-10 * seconds)
            let coefficient = velocity + 10 * position
            return Self(position: decay * (position + coefficient * seconds),
                        velocity: decay * (velocity - 10 * coefficient * seconds))
        }
    }

    private struct Motion {
        /// Pose relative to the virtual target.
        let pose: Pose
        /// Virtual target in row-offset coordinates, on the opposite side of zero from the start.
        let target: Double
        let start: Double

        init(position: Double, velocity: Double, start: Double) {
            target = -copysign(min(LyricsLineSpring.maximumArrivalBias, abs(position) * LyricsLineSpring.arrivalBias),
                               position)
            pose = Pose(position: position - target, velocity: velocity)
            self.start = start
        }

        func sample(at time: Double) -> Pose {
            guard time - start < 1.2 else { return Pose(position: 0, velocity: 0) }
            let relative = pose.sample(after: max(0, time - start))
            let position = relative.position + target
            // Stop at zero rather than continuing toward the virtual target.
            guard position * target < 0 else { return Pose(position: 0, velocity: 0) }
            return Pose(position: position, velocity: relative.velocity)
        }
    }

    private var motions: [TimedLyrics.Row: Motion] = [:]
    private(set) var endTime: Double?

    func offset(for row: TimedLyrics.Row, at time: Double) -> Double {
        motions[row]?.sample(at: time).position ?? 0
    }

    mutating func move(rows: [TimedLyrics.Row], reference: TimedLyrics.Row, delta: Double, at time: Double) {
        guard abs(delta) >= 0.5, let referenceIndex = rows.firstIndex(of: reference) else { return }
        let retargeting = endTime.map { time < $0 } ?? false
        var next: [TimedLyrics.Row: Motion] = [:]
        for (index, row) in rows.enumerated() {
            let previous = retargeting ? motions[row] : nil
            let pose = previous?.sample(at: time) ?? Pose(position: 0, velocity: 0)
            let steps = delta >= 0 ? index - referenceIndex : referenceIndex - index
            let delay = retargeting ? max(0, (previous?.start ?? time) - time) : Double(min(4, max(0, steps))) * 0.05
            let position = pose.position + delta
            // Retain only momentum that approaches the new target without crossing it.
            let velocity = min(max(pose.velocity, min(0, -10 * position)), max(0, -10 * position))
            next[row] = Motion(position: position, velocity: velocity, start: time + delay)
        }
        motions = next
        endTime = next.values.map { $0.start + 1.2 }.max()
    }

    mutating func stop() {
        motions.removeAll()
        endTime = nil
    }
}
