import Foundation

nonisolated struct MoodDensityGrid: Sendable {
    static let size = 32
    /// Indexed by danceability, then energy, both in ascending order.
    let counts: [[Int]]
    let analyzedCount: Int
    let totalCount: Int
}

nonisolated struct MoodPlaylistSelection: Sendable {
    struct Bounds: Sendable, Equatable {
        var lower: Double
        var upper: Double

        var isValid: Bool { lower >= 0 && lower < upper && upper <= 1 }
    }

    var energy = Bounds(lower: 0.25, upper: 0.75)
    var danceability = Bounds(lower: 0.25, upper: 0.75)
    var brightness = Bounds(lower: 0, upper: 1)

    init() {}

    init?(config: SmartPlaylistConfig) {
        let root = config.root
        guard root.match == .all, root.groups.isEmpty, (2...3).contains(root.rules.count) else { return nil }
        func bounds(_ field: SmartRuleField) -> Bounds? {
            guard let rule = root.rules.first(where: { $0.field == field && $0.op == .between }),
                  case .range(let lower, let upper) = try? rule.operand() else { return nil }
            return Bounds(lower: lower, upper: upper)
        }
        guard let energy = bounds(.energy), let danceability = bounds(.danceability) else { return nil }
        self.energy = energy
        self.danceability = danceability
        if root.rules.count == 3 {
            guard let brightness = bounds(.brightness) else { return nil }
            self.brightness = brightness
        }
        guard isValid else { return nil }
    }

    var isValid: Bool { energy.isValid && danceability.isValid && brightness.isValid }

    func config(limit: SmartPlaylistLimit, liveUpdating: Bool) throws -> SmartPlaylistConfig {
        guard isValid else { throw PlaylistError.invalidRule }
        func rule(_ field: SmartRuleField, _ bounds: Bounds) -> SmartRule {
            SmartRule(field: field, op: .between, value: .list([.number(bounds.lower), .number(bounds.upper)]))
        }
        var rules = [rule(.energy, energy), rule(.danceability, danceability)]
        if brightness != Bounds(lower: 0, upper: 1) { rules.append(rule(.brightness, brightness)) }
        let config = SmartPlaylistConfig(root: SmartRuleGroup(rules: rules), limit: limit, liveUpdating: liveUpdating)
        try config.validate()
        return config
    }
}

extension SmartRule {
    /// Creation's editor checks, separate from decoding and evaluating saved rules.
    nonisolated var isValidInFilterEditor: Bool {
        guard let operand = try? operand() else { return false }
        switch operand {
        case .text(let value): return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .range(let lower, let upper): return lower <= upper
        case .number, .bool: return true
        }
    }
}
