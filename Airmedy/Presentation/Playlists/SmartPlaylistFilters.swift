import SwiftUI

enum SmartPlaylistNumberInput {
    static func parse(_ input: String, locale: Locale) -> NSNumber? {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return 0 }
        var range = NSRange(location: 0, length: text.utf16.count)
        var value: AnyObject?
        guard (try? formatter.getObjectValue(&value, for: text, range: &range)) != nil,
              range.location == 0, range.length == text.utf16.count else { return nil }
        return value as? NSNumber
    }

    static func limitCount(_ input: String, locale: Locale) -> Int? {
        guard let number = parse(input, locale: locale), number.doubleValue.isFinite else { return nil }
        return number.doubleValue <= 1 ? 1 : Int(number.stringValue)
    }

    static func format(_ number: Double, locale: Locale) -> String {
        number.formatted(.number.grouping(.never).precision(.significantDigits(1...17)).locale(locale))
    }
}

struct SmartPlaylistFilterDraft {
    struct Rule: Identifiable, Equatable {
        static let fields: [SmartRuleField] = [
            .genre, .artist, .year, .bpm, .playCount, .duration, .bitrate, .isFavorite, .addedAt
        ]
        private static let operatorOrder: [SmartRuleOperator] = [
            .is, .isNot, .contains, .gt, .lt, .gte, .lte, .between, .inLastDays
        ]

        let id = UUID()
        private(set) var field: SmartRuleField = .genre
        private(set) var op: SmartRuleOperator = .is
        var value = ""
        var upper = "0"
        var flag = true

        var operators: [SmartRuleOperator] {
            Self.operatorOrder.filter { field.operators.contains($0) && (field != .playCount || $0 != .between) }
        }

        mutating func selectField(_ field: SmartRuleField) {
            self.field = field
            op = operators[0]
            value = field.valueKind == .number ? "0" : ""
            upper = "0"
            flag = true
        }

        mutating func selectOperator(_ op: SmartRuleOperator) {
            if op == .between && self.op != .between {
                value = "0"
                upper = "0"
            }
            self.op = op
        }

        func rule(locale: Locale) -> SmartRule {
            func number(_ text: String) -> SmartRuleValue {
                guard let number = SmartPlaylistNumberInput.parse(text, locale: locale) else { return .text("") }
                return .number(number.doubleValue)
            }
            let operand: SmartRuleValue = switch field.valueKind {
            case .text: .text(value)
            case .bool: .bool(flag)
            case .number: op == .between ? .list([number(value), number(upper)]) : number(value)
            }
            return SmartRule(field: field, op: op, value: operand)
        }
    }

    struct Group: Identifiable {
        let id = UUID()
        var match: SmartRuleMatch = .all
        var rules: [Rule] = []
    }

    var match: SmartRuleMatch = .all
    var groups: [Group] = []
    var ruleCount: Int { groups.reduce(0) { $0 + $1.rules.count } }

    init() {}

    init?(root: SmartRuleGroup, locale: Locale) {
        // Flattening a deeper tree can change how mixed All/Any groups match tracks.
        guard root.groups.allSatisfy({ $0.groups.isEmpty }), root.ruleCount <= SmartPlaylistConfig.maxRules else { return nil }
        // The editor skips empty groups on save, which would narrow an existing match-all branch.
        guard root.match != .any || !root.groups.contains(where: { $0.rules.isEmpty }) else { return nil }
        match = root.match
        var leaves = root.groups
        if !root.rules.isEmpty { leaves.insert(SmartRuleGroup(match: root.match, rules: root.rules), at: 0) }
        for leaf in leaves {
            var group = Group(match: leaf.match)
            for stored in leaf.rules {
                var rule = Rule()
                guard Rule.fields.contains(stored.field), let operand = try? stored.operand() else { return nil }
                rule.selectField(stored.field)
                guard rule.operators.contains(stored.op) else { return nil }
                rule.selectOperator(stored.op)
                switch operand {
                case .text(let value): rule.value = value
                case .bool(let flag): rule.flag = flag
                case .number(let value): rule.value = SmartPlaylistNumberInput.format(value, locale: locale)
                case .range(let lower, let upper):
                    rule.value = SmartPlaylistNumberInput.format(lower, locale: locale)
                    rule.upper = SmartPlaylistNumberInput.format(upper, locale: locale)
                }
                group.rules.append(rule)
            }
            groups.append(group)
        }
    }

    func config(locale: Locale, limit: SmartPlaylistLimit, liveUpdating: Bool) throws -> SmartPlaylistConfig {
        let children = groups.filter { !$0.rules.isEmpty }.map { group in
            SmartRuleGroup(match: group.match, rules: group.rules.map { $0.rule(locale: locale) })
        }
        let config = SmartPlaylistConfig(root: SmartRuleGroup(match: match, groups: children),
                                         limit: limit, liveUpdating: liveUpdating)
        try config.validate()
        guard children.allSatisfy({ $0.rules.allSatisfy(\.isValidInFilterEditor) }) else { throw PlaylistError.invalidRule }
        return config
    }
}

struct SmartPlaylistFilters: View {
    @Environment(\.themePalette) private var palette
    @Binding var draft: SmartPlaylistFilterDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if draft.groups.count > 1 {
                matchSelect("playlists.smart.match_groups_label", selection: $draft.match)
            }
            ForEach($draft.groups) { $group in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        matchSelect("playlists.smart.match_label", selection: $group.match)
                        Spacer()
                        Button("playlists.smart.remove_group", systemImage: "xmark") {
                            let id = group.id
                            draft.groups.removeAll { $0.id == id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(SmartPlaylistRemoveButtonStyle())
                    }

                    ForEach($group.rules) { $rule in
                        SmartPlaylistFilterRow(draft: $rule) {
                            let id = rule.id
                            group.rules.removeAll { $0.id == id }
                        }
                    }

                    if group.rules.isEmpty {
                        Text("playlists.smart.no_rules").font(.caption).foregroundStyle(palette.muted)
                    }

                    Button("playlists.smart.add_rule", systemImage: "plus") {
                        group.rules.append(.init())
                    }
                    .tint(palette.text)
                    .accessibilityIdentifier("playlists.smart.addRule")
                    .disabled(draft.ruleCount >= SmartPlaylistConfig.maxRules)
                }
                .padding(10)
                .background(palette.text.opacity(0.04), in: .rect(cornerRadius: 8))
            }

            if draft.groups.isEmpty {
                Text("playlists.smart.no_rules")
                    .font(.callout)
                    .foregroundStyle(palette.muted)
            }

            HStack {
                Button("playlists.smart.add_group", systemImage: "folder.badge.plus") {
                    draft.groups.append(.init())
                }
                .tint(palette.text)
                .accessibilityIdentifier("playlists.smart.addGroup")
                Spacer()
                Text("playlists.smart.rule_count \(draft.ruleCount) \(SmartPlaylistConfig.maxRules)")
                    .monospacedDigit()
                    .foregroundStyle(draft.ruleCount >= SmartPlaylistConfig.maxRules ? palette.warning : palette.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func matchSelect(_ title: LocalizedStringKey, selection: Binding<SmartRuleMatch>) -> some View {
        AppSelect(label: title, selection: selection, options: [.all, .any], showsLabel: true) { match in
            match == .all ? "playlists.smart.match_all" : "playlists.smart.match_any"
        }
        .frame(width: 280, alignment: .leading)
    }
}

private struct SmartPlaylistFilterRow: View {
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @State private var touched = false
    @Binding var draft: SmartPlaylistFilterDraft.Rule
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                AppSelect(label: "playlists.smart.rule_field",
                          selection: Binding(get: { draft.field }, set: { draft.selectField($0) }),
                          options: SmartPlaylistFilterDraft.Rule.fields, identifier: "playlists.smart.ruleField") { field in
                    LocalizedStringKey("playlists.smart.field_" + field.rawValue)
                }
                .frame(width: 144)

                AppSelect(label: "playlists.smart.rule_operator",
                          selection: Binding(get: { draft.op }, set: { draft.selectOperator($0) }),
                          options: draft.operators, identifier: "playlists.smart.ruleOperator") { op in
                    LocalizedStringKey("playlists.smart.op_" + op.rawValue)
                }
                .frame(width: 160)

                if draft.field.valueKind == .bool {
                    AppSelect(label: "playlists.smart.rule_value", selection: $draft.flag, options: [true, false]) { flag in
                        flag ? "common.yes" : "common.no"
                    }
                } else {
                    let between = draft.op == .between
                    AppTextField(label: between ? "playlists.smart.range_min" : "playlists.smart.rule_value",
                                 text: $draft.value, showsLabel: false, clearable: false,
                                 fieldIdentifier: "playlists.smart.ruleValue")
                    if between {
                        Text("playlists.smart.range_and").foregroundStyle(palette.muted)
                        AppTextField(label: "playlists.smart.range_max", text: $draft.upper, showsLabel: false, clearable: false)
                    }
                }

                Button("common.delete", systemImage: "xmark", action: remove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(SmartPlaylistRemoveButtonStyle())
            }
            if touched && !draft.rule(locale: locale).isValidInFilterEditor {
                Text("playlists.smart.rule_invalid").font(.caption).foregroundStyle(palette.warning)
                    .accessibilityIdentifier("playlists.smart.ruleError")
            }
        }
        .onChange(of: draft) { _, _ in touched = true }
    }
}

private struct SmartPlaylistRemoveButtonStyle: ButtonStyle {
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.text)
            .frame(width: 36, height: 36)
            .background(palette.text.opacity(configuration.isPressed ? 0.14 : 0.06), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
            .opacity(isEnabled ? 1 : 0.45)
    }
}
