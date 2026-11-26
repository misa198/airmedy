import AppKit
import SwiftUI

struct LyricsSearchPreview: View {
    @Environment(\.themePalette) private var palette
    @State private var state = LoadState.loading
    @State private var credit: AttributedString?

    let result: LyricsSearchResult
    let rendered: Bool
    let service: LyricsService

    private enum LoadState {
        case loading
        case ready(LyricsPreviewContent)
        case invalid
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView().controlSize(.small)
            case .ready(.raw(let content)):
                RawLyricsEditor(content: content)
            case .ready(.rendered(let lines)):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(lines.indices, id: \.self) { index in
                            let line = lines[index]
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: line.words.map(\.word).joined())
                                let romanization = line.displayRomanization
                                if !romanization.isEmpty {
                                    Text(verbatim: romanization)
                                        .font(.callout)
                                        .foregroundStyle(palette.muted)
                                }
                                if !line.translatedLyric.isEmpty {
                                    Text(verbatim: line.translatedLyric)
                                        .font(.callout)
                                        .foregroundStyle(palette.muted)
                                }
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            case .invalid:
                Text("lyrics.find.invalid")
                    .foregroundStyle(palette.muted)
                    .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let credit {
                VStack(spacing: 0) {
                    Rectangle().fill(palette.separator).frame(height: 1)
                    LyricsCreditFooter(credit: credit)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .background(palette.surface)
                .accessibilityIdentifier("lyrics.find.creditFooter")
            }
        }
        .accessibilityIdentifier("lyrics.find.preview")
        .task {
            do {
                let content = try await service.preview(result, rendered: rendered)
                try Task.checkCancellation()
                credit = LyricsCreditRow.parse(result.credit)
                state = .ready(content)
            } catch {
                if !Task.isCancelled { state = .invalid }
            }
        }
    }
}

struct LyricsCreditFooter: NSViewRepresentable {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    let credit: AttributedString

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityIdentifier("lyrics.credit")
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let prefix = String(localized: LocalizedStringResource("lyrics.credit_prefix", locale: locale))
        let content = NSMutableAttributedString(string: prefix)
        let body = (try? NSAttributedString(credit, including: \.appKit))
            ?? NSAttributedString(string: String(credit.characters))
        content.append(body)
        let range = NSRange(location: 0, length: content.length)
        content.addAttributes([.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(palette.text)], range: range)
        var offset = (prefix as NSString).length
        for run in credit.runs {
            let length = String(credit[run.range].characters).utf16.count
            var font = NSFont.systemFont(ofSize: 12)
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            }
            if run.inlinePresentationIntent?.contains(.emphasized) == true {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            content.addAttribute(.font, value: font, range: NSRange(location: offset, length: length))
            offset += length
        }
        view.linkTextAttributes = [.foregroundColor: NSColor(palette.text),
                                   .underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .cursor: NSCursor.pointingHand]
        view.textStorage?.setAttributedString(content)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0,
              let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}

private struct RawLyricsEditor: NSViewRepresentable {
    @Environment(\.themePalette) private var palette
    let content: String

    func makeNSView(context: Context) -> NSStackView {
        let scrollView = EditorScrollView()
        let editor = NSTextView(frame: scrollView.contentView.bounds)
        editor.isEditable = false
        editor.isRichText = false
        editor.drawsBackground = false
        editor.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        editor.isHorizontallyResizable = true
        editor.isVerticallyResizable = true
        let layoutLimit = CGFloat.greatestFiniteMagnitude
        editor.maxSize = NSSize(width: layoutLimit, height: layoutLimit)
        editor.textContainer?.containerSize = editor.maxSize
        editor.textContainer?.widthTracksTextView = false
        editor.textContainerInset = NSSize(width: 6, height: 12)
        editor.string = content

        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = editor
        let gutter = LineNumberGutter(editor: editor)
        scrollView.gutter = gutter

        let stack = NSStackView(views: [gutter, scrollView])
        stack.orientation = .horizontal
        stack.alignment = .top
        stack.spacing = 0
        gutter.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
        scrollView.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
        return stack
    }

    func updateNSView(_ stack: NSStackView, context: Context) {
        guard let scrollView = stack.arrangedSubviews.last as? EditorScrollView else { return }
        (scrollView.documentView as? NSTextView)?.textColor = NSColor(palette.text)
        scrollView.gutter?.palette = palette
        scrollView.gutter?.needsDisplay = true
    }
}

private final class EditorScrollView: NSScrollView {
    weak var gutter: LineNumberGutter?

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        gutter?.needsDisplay = true
    }
}

private final class LineNumberGutter: NSView {
    private weak var editor: NSTextView?
    private let lineNumbers: [Int: Int]
    private let textLength: Int
    var palette = ThemePalette(theme: .light)

    init(editor: NSTextView) {
        self.editor = editor
        let text = editor.string as NSString
        textLength = text.length
        var numbers = [0: 1]
        var start = 0
        while start < text.length {
            var end = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            if contentsEnd < end { numbers[end] = numbers.count + 1 }
            start = end
        }
        lineNumbers = numbers
        super.init(frame: .zero)
        setAccessibilityElement(false)
        let digits = max(2, String(numbers.count).count)
        let width = (String(repeating: "0", count: digits) as NSString)
            .size(withAttributes: [.font: Self.font]).width.rounded(.up) + 16
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    override var isFlipped: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        editor?.enclosingScrollView?.scrollWheel(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(palette.surface).setFill()
        bounds.fill()
        NSColor(palette.separator).setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()

        guard let editor, let layout = editor.layoutManager,
              let container = editor.textContainer else { return }
        let origin = editor.textContainerOrigin
        let visible = NSRect(x: 0, y: editor.visibleRect.minY - origin.y,
                             width: editor.bounds.width, height: editor.visibleRect.height)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor(palette.muted)]

        func drawNumber(at index: Int, in fragment: NSRect) {
            guard let number = lineNumbers[index] else { return }
            let label = String(number) as NSString
            let size = label.size(withAttributes: attributes)
            let y = convert(NSPoint(x: 0, y: fragment.midY + origin.y), from: editor).y
            label.draw(at: NSPoint(x: bounds.maxX - size.width - 8, y: y - size.height / 2), withAttributes: attributes)
        }

        layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
            drawNumber(at: layout.characterIndexForGlyph(at: range.location), in: fragment)
        }
        if layout.extraLineFragmentTextContainer === container {
            drawNumber(at: textLength, in: layout.extraLineFragmentRect)
        }
    }
}
