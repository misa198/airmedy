import Foundation

struct LibraryIndexEntry: Identifiable, Sendable {
    let label: String
    let targetID: String
    var id: String { label }
}

enum LibraryText {
    struct AlphabeticalKey: Comparable {
        let text: String
        let group: Int

        init(_ value: String) {
            text = LibraryText.normalized(value.trimmingCharacters(in: .whitespacesAndNewlines))
            switch text.first ?? " " {
            case "a"..."z": group = 0
            case "0"..."9": group = 1
            default: group = 2
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.group, lhs.text) < (rhs.group, rhs.text)
        }
    }

    static func indexLabel(_ text: String) -> String {
        let initial = normalized(text).prefix(1).uppercased()
        return initial.count == 1 && ("A"..."Z").contains(initial) ? initial : "#"
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "đ", with: "d")
    }
}
