import Foundation

struct LibraryIndexEntry: Identifiable, Sendable {
    let label: String
    let targetID: String
    var id: String { label }
}

enum LibraryText {
    static func indexLabel(_ text: String) -> String {
        let initial = normalized(text).prefix(1).uppercased()
        return initial.count == 1 && ("A"..."Z").contains(initial) ? initial : "#"
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "đ", with: "d")
    }
}
