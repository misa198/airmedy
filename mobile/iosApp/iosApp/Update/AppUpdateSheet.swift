import SwiftUI

/// The update notice (Android `AppUpdateDialog`): version, GitHub release notes, Later and Update.
/// Update opens the release page; both actions dismiss without forgetting the version.
struct AppUpdateSheet: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.openURL) private var openURL

    let update: PendingAppUpdate
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("app_update_version \(update.version)")
                        .font(.headline)
                        .foregroundStyle(colors.textMain)
                    if ReleaseNotesMarkdown.blocks(update.notes).isEmpty {
                        Text("app_update_no_notes")
                            .foregroundStyle(colors.textMuted)
                    } else {
                        ReleaseNotesMarkdown(markdown: update.notes)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button(action: dismiss) {
                        Text("app_update_later").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(colors.textMain)
                    .accessibilityIdentifier("appUpdate.later")
                    Button {
                        dismiss()
                        openURL(update.releaseURL)
                    } label: {
                        Text("app_update_action").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(colors.primary)
                    .accessibilityIdentifier("appUpdate.update")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(colors.background)
            }
            .navigationTitle(Text("app_update_title"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(colors.background)
        .accessibilityIdentifier("appUpdate.sheet")
    }
}

/// GitHub release notes as headings, list items, quotes, code and paragraphs with inline Markdown
/// (emphasis, code, links). Images and HTML are not rendered; their text is kept.
struct ReleaseNotesMarkdown: View {
    @Environment(\.airmedyColors) private var colors

    let markdown: String

    enum Block: Equatable {
        case heading(level: Int, text: String)
        case bullet(marker: String, text: String)
        case quote(String)
        case code(String)
        case paragraph(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.blocks(markdown).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .tint(colors.primary)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(_ block: Block) -> some View {
        switch block {
        case let .heading(level, text):
            Self.inline(text)
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                .foregroundStyle(colors.textMain)
                .padding(.top, 4)
        case let .bullet(marker, text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker)
                    .foregroundStyle(colors.textMuted)
                    .frame(minWidth: 18, alignment: .leading)
                Self.inline(text).foregroundStyle(colors.textMain)
            }
        case let .quote(text):
            Self.inline(text)
                .foregroundStyle(colors.textMuted)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(colors.borderGlass).frame(width: 3)
                }
        case let .code(text):
            Text(verbatim: text)
                .font(.callout.monospaced())
                .foregroundStyle(colors.textMain)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(colors.card, in: RoundedRectangle(cornerRadius: 8))
        case let .paragraph(text):
            Self.inline(text).foregroundStyle(colors.textMain)
        }
    }

    private static func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let attributed = try? AttributedString(markdown: text, options: options) else {
            return Text(verbatim: text)
        }
        return Text(attributed)
    }

    static func blocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }

        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(raw)
                continue
            }
            if line.isEmpty || line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) && line.count >= 3 {
                flush()
            } else if let heading = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#"),
                      line[heading] == " ", line.distance(from: line.startIndex, to: heading) <= 6 {
                flush()
                blocks.append(.heading(level: line.distance(from: line.startIndex, to: heading),
                                       text: String(line[heading...]).trimmingCharacters(in: .whitespaces)))
            } else if let marker = ["- ", "* ", "+ "].first(where: line.hasPrefix) {
                flush()
                blocks.append(.bullet(marker: "•", text: String(line.dropFirst(marker.count))))
            } else if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
                      line[line.index(after: dot)...].hasPrefix(" ") {
                flush()
                blocks.append(.bullet(marker: String(line[...dot]),
                                      text: String(line[line.index(dot, offsetBy: 2)...])))
            } else if line.hasPrefix(">") {
                flush()
                blocks.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else {
                paragraph.append(line)
            }
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }
}

#Preview {
    AppUpdateSheet(
        update: PendingAppUpdate(
            version: "1.1.0",
            notes: "## Features\n\n- **Mood Radio** on iOS\n- Faster `sync`\n\n> Requires iOS 26.1 or later.\n\nSee [the docs](https://github.com/misa198/airmedy).",
            releaseURL: URL(string: "https://github.com/misa198/airmedy/releases")!),
        dismiss: {})
}
