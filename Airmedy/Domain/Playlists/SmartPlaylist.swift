import Foundation

/// Desktop smart-playlist allowlist (`internal/app/playlist/smart_rules.go`). Raw values are
/// the persisted JSON names; unknown names are rejected rather than reaching storage queries.
nonisolated enum SmartRuleField: String, Sendable, CaseIterable, Codable {
    case genre, artist, year, bpm
    case playCount = "play_count"
    case duration, bitrate, energy, danceability, brightness
    case isFavorite = "is_favorite"
    case addedAt = "added_at"

    enum ValueKind: Sendable { case text, number, bool }

    var valueKind: ValueKind {
        switch self {
        case .genre, .artist: .text
        case .isFavorite: .bool
        default: .number
        }
    }

    var operators: Set<SmartRuleOperator> {
        switch self {
        case .genre, .artist: [.is, .isNot, .contains]
        case .isFavorite: [.is]
        case .addedAt: [.inLastDays]
        default: [.gt, .lt, .gte, .lte, .between]
        }
    }
}

nonisolated enum SmartRuleOperator: String, Sendable, CaseIterable, Codable {
    case `is`, contains, gt, lt, gte, lte, between
    case isNot = "is_not"
    case inLastDays = "in_last_days"
}

/// JSON rule value: a string, number, bool, or `[min, max]` list.
nonisolated enum SmartRuleValue: Sendable, Equatable, Codable {
    case text(String)
    case number(Double)
    case bool(Bool)
    case list([SmartRuleValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .text(value) }
        else if let value = try? container.decode([SmartRuleValue].self) { self = .list(value) }
        else { throw PlaylistError.invalidRule }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .list(let value): try container.encode(value)
        }
    }

    /// Desktop `toFloat`: numbers, or numeric strings from form input.
    var number: Double? {
        let value: Double? = switch self {
        case .number(let number): number
        case .text(let text): Double(text)
        default: nil
        }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// A rule checked against the allowlist and its value shape.
nonisolated enum SmartRuleOperand: Sendable, Equatable {
    case text(String)
    case number(Double)
    case range(Double, Double)
    case bool(Bool)
}

nonisolated struct SmartRule: Sendable, Equatable, Codable {
    var field: SmartRuleField
    var op: SmartRuleOperator
    var value: SmartRuleValue

    init(field: SmartRuleField, op: SmartRuleOperator, value: SmartRuleValue) {
        self.field = field
        self.op = op
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case field, op, value }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let field = SmartRuleField(rawValue: try container.decode(String.self, forKey: .field)),
              let op = SmartRuleOperator(rawValue: try container.decode(String.self, forKey: .op)) else {
            throw PlaylistError.invalidRule
        }
        self.init(field: field, op: op, value: try container.decode(SmartRuleValue.self, forKey: .value))
    }

    func operand() throws -> SmartRuleOperand {
        guard field.operators.contains(op) else { throw PlaylistError.invalidRule }
        switch (field.valueKind, value) {
        case (.text, .text(let text)): return .text(text)
        case (.bool, .bool(let flag)): return .bool(flag)
        case (.number, .list(let values)) where op == .between:
            guard values.count == 2, let low = values[0].number, let high = values[1].number else {
                throw PlaylistError.invalidRule
            }
            return .range(low, high)
        case (.number, _) where op != .between:
            guard let number = value.number else { throw PlaylistError.invalidRule }
            return .number(number)
        default:
            throw PlaylistError.invalidRule
        }
    }
}

nonisolated enum SmartRuleMatch: String, Sendable, Codable {
    case all, any

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        // Desktop treats an empty match as "all".
        guard let match = raw.isEmpty ? .all : SmartRuleMatch(rawValue: raw) else { throw PlaylistError.invalidRule }
        self = match
    }
}

/// One rule-tree node: its rules and child groups all combine through `match`.
nonisolated struct SmartRuleGroup: Sendable, Equatable, Codable {
    var match: SmartRuleMatch = .all
    var rules: [SmartRule] = []
    var groups: [SmartRuleGroup] = []

    init(match: SmartRuleMatch = .all, rules: [SmartRule] = [], groups: [SmartRuleGroup] = []) {
        self.match = match
        self.rules = rules
        self.groups = groups
    }

    private enum CodingKeys: String, CodingKey { case match, rules, groups }

    init(from decoder: Decoder) throws {
        // Older desktop builds could omit keys; encoding always writes all three.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        match = try container.decodeIfPresent(SmartRuleMatch.self, forKey: .match) ?? .all
        rules = try container.decodeIfPresent([SmartRule].self, forKey: .rules) ?? []
        groups = try container.decodeIfPresent([SmartRuleGroup].self, forKey: .groups) ?? []
    }

    var ruleCount: Int { rules.count + groups.reduce(0) { $0 + $1.ruleCount } }

    var containsFavoriteRule: Bool {
        rules.contains { $0.field == .isFavorite } || groups.contains { $0.containsFavoriteRule }
    }
}

nonisolated enum SmartPlaylistOrder: String, Sendable, CaseIterable, Codable {
    case random, album, artist, genre, title
    case mostPlayed = "most_played"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let order = raw.isEmpty ? .title : SmartPlaylistOrder(rawValue: raw) else { throw PlaylistError.invalidLimit }
        self = order
    }
}

nonisolated struct SmartPlaylistLimit: Sendable, Equatable, Codable {
    var enabled = false
    var count = 25
    var by: SmartPlaylistOrder = .random

    init(enabled: Bool = false, count: Int = 25, by: SmartPlaylistOrder = .random) {
        self.enabled = enabled
        self.count = count
        self.by = by
    }

    private enum CodingKeys: String, CodingKey { case enabled, count, by }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        count = try container.decodeIfPresent(Int.self, forKey: .count) ?? 0
        by = try container.decodeIfPresent(SmartPlaylistOrder.self, forKey: .by) ?? .title
    }
}

nonisolated struct SmartPlaylistConfig: Sendable, Equatable, Codable {
    /// Mirrors the frontend `MAX_RULES`; enforced here because UI limits are not a boundary.
    static let maxRules = 16

    var root = SmartRuleGroup()
    var limit = SmartPlaylistLimit()
    /// True recomputes on every read; false serves the snapshot taken when rules were saved.
    var liveUpdating = false

    init(root: SmartRuleGroup = SmartRuleGroup(), limit: SmartPlaylistLimit = SmartPlaylistLimit(), liveUpdating: Bool = false) {
        self.root = root
        self.limit = limit
        self.liveUpdating = liveUpdating
    }

    private enum CodingKeys: String, CodingKey {
        case root, limit
        case liveUpdating = "live_updating"
    }

    init(from decoder: Decoder) throws {
        // Go zero values apply to missing keys.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = try container.decodeIfPresent(SmartRuleGroup.self, forKey: .root) ?? SmartRuleGroup()
        limit = try container.decodeIfPresent(SmartPlaylistLimit.self, forKey: .limit)
            ?? SmartPlaylistLimit(enabled: false, count: 0, by: .title)
        liveUpdating = try container.decodeIfPresent(Bool.self, forKey: .liveUpdating) ?? false
    }

    /// Desktop `marshalRules`: allowlist and value shape, 1...16 rules, positive enabled limit.
    func validate() throws {
        func check(_ group: SmartRuleGroup) throws {
            for rule in group.rules { _ = try rule.operand() }
            for child in group.groups { try check(child) }
        }
        try check(root)
        let count = root.ruleCount
        if count == 0 { throw PlaylistError.noRules }
        if count > Self.maxRules { throw PlaylistError.tooManyRules }
        if limit.enabled && limit.count <= 0 { throw PlaylistError.invalidLimit }
    }

    /// Live playlists reading `is_favorite` must refresh when a favorite changes.
    var dependsOnFavorites: Bool { liveUpdating && root.containsFavoriteRule }

    /// Configured limit (when enabled) bounded by an optional preview cap; nil means unlimited.
    func effectiveLimit(cap: Int?) -> Int? {
        let configured = limit.enabled && limit.count > 0 ? limit.count : nil
        guard let cap, cap > 0 else { return configured }
        return min(configured ?? cap, cap)
    }

    /// Order applied before truncation; unlimited matches use the desktop default (title).
    var order: SmartPlaylistOrder { limit.enabled ? limit.by : .title }

    /// Favorites as a live rule, so it shares the bounded rule query (desktop preview path).
    static let favorites = SmartPlaylistConfig(
        root: SmartRuleGroup(rules: [SmartRule(field: .isFavorite, op: .is, value: .bool(true))]),
        liveUpdating: true)
}
