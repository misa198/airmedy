import Foundation

nonisolated enum PlaybackState: String, Sendable, Codable { case playing, paused, stopped }
nonisolated enum RepeatMode: String, Sendable, Codable {
    case off, one, all

    /// Repeat control cycles off → all → one → off.
    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

nonisolated struct PlaybackQueue: Sendable {
    private(set) var original: [String] = []
    private(set) var order: [String] = []
    private(set) var index = -1
    private(set) var shuffle = false
    var repeatMode: RepeatMode = .off
    var maxSize = 1000

    var current: String? { order.indices.contains(index) ? order[index] : nil }
    var next: String? {
        guard !order.isEmpty else { return nil }
        if repeatMode == .one { return current }
        let nextIndex = index + 1
        return order.indices.contains(nextIndex) ? order[nextIndex] : (repeatMode == .all ? order.first : nil)
    }

    mutating func replace(_ ids: [String], start: Int, shuffled: Bool = false) {
        original = Array(unique(ids).prefix(maxSize))
        order = original
        shuffle = shuffled
        if shuffled { order.shuffle() }
        index = shuffled ? (order.isEmpty ? -1 : 0) : (original.indices.contains(start) ? start : (original.isEmpty ? -1 : 0))
    }

    mutating func restore(original ids: [String], order active: [String], current id: String?, shuffle enabled: Bool) {
        original = Array(unique(ids).prefix(maxSize))
        let selected = Set(original)
        let valid = unique(active).filter { selected.contains($0) }
        order = enabled && Set(valid) == selected ? valid : original
        shuffle = enabled && Set(valid) == selected
        index = id.flatMap { order.firstIndex(of: $0) } ?? -1
    }

    mutating func advance() -> String? {
        guard !order.isEmpty else { return nil }
        if repeatMode == .one {
            if current == nil { index = min(max(index, 0), order.count - 1) }
            return current
        }
        let nextIndex = index + 1
        if order.indices.contains(nextIndex) { index = nextIndex; return current }
        if repeatMode == .all { index = 0; return current }
        index = order.count
        return nil
    }

    mutating func previous() -> String? {
        guard !order.isEmpty else { return nil }
        index = index > 0 ? index - 1 : (repeatMode == .all ? order.count - 1 : 0)
        return current
    }

    mutating func select(_ id: String) -> Bool {
        guard let found = order.firstIndex(of: id) else { return false }
        index = found
        return true
    }

    mutating func setShuffle(_ enabled: Bool) {
        guard shuffle != enabled else { return }
        let id = current
        if enabled {
            let kept = order.indices.contains(index) ? Array(order.prefix(index + 1)) : []
            order = kept + Array(order.dropFirst(kept.count).shuffled())
        } else { order = original }
        shuffle = enabled
        index = id.flatMap { order.firstIndex(of: $0) } ?? -1
    }

    mutating func playNext(_ id: String) {
        playNext(contentsOf: [id])
    }

    @discardableResult
    mutating func playNext(contentsOf ids: [String]) -> [String] {
        let incoming = Array(unique(ids.filter { $0 != current }).prefix(incomingCapacity))
        guard !incoming.isEmpty else { return [] }
        removeAll(Set(incoming))
        let at = min(max(index + 1, 0), order.count)
        order.insert(contentsOf: incoming, at: at)
        original.insert(contentsOf: incoming, at: at)
        trim()
        return incoming
    }

    mutating func append(_ id: String) {
        append(contentsOf: [id])
    }

    @discardableResult
    mutating func append(contentsOf ids: [String]) -> [String] {
        var seen = Set(order)
        let eligible = ids.filter { seen.insert($0).inserted }
        let incoming = Array(eligible.prefix(incomingCapacity))
        guard !incoming.isEmpty else { return [] }
        if maxSize > 0 { trim(to: maxSize - incoming.count) }
        order.append(contentsOf: incoming)
        original.append(contentsOf: incoming)
        return incoming
    }

    mutating func remove(_ id: String) {
        removeAll([id])
    }

    mutating func removeAll(_ ids: Set<String>) {
        let removesCurrent = current.map(ids.contains) ?? false
        index -= order.prefix(max(index, 0)).count(where: ids.contains)
        order.removeAll(where: ids.contains)
        original.removeAll(where: ids.contains)
        if removesCurrent && index >= order.count {
            index = order.isEmpty ? -1 : (repeatMode == .all ? 0 : order.count)
        }
    }

    mutating func reorder(_ ids: [String]) -> Bool {
        guard ids.count == order.count, Set(ids) == Set(order) else { return false }
        let id = current
        order = ids
        if !shuffle { original = ids }
        index = id.flatMap { order.firstIndex(of: $0) } ?? -1
        return true
    }

    mutating func setMaxSize(_ size: Int) {
        maxSize = size
        trim()
    }

    private mutating func trim() {
        if maxSize > 0 { trim(to: maxSize) }
    }

    private var incomingCapacity: Int {
        maxSize > 0 ? maxSize - (current == nil ? 0 : 1) : Int.max
    }

    private mutating func trim(to limit: Int) {
        let excess = order.count - limit
        guard excess > 0 else { return }
        let historyCount = min(excess, max(0, index))
        let futureCount = excess - historyCount
        let removed = Set(order.prefix(historyCount)).union(order.suffix(futureCount))
        order.removeFirst(historyCount)
        order.removeLast(futureCount)
        original.removeAll(where: removed.contains)
        index -= historyCount
    }

    private func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
