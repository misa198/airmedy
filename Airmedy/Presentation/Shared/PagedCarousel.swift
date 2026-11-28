import SwiftUI

/// A paged grid section: Home carousels and desktop `SearchSection.vue`.
struct PagedCarousel<Item: Identifiable, Card: View>: View {
    /// Home headings use the accent; desktop `SearchSection.vue` uses a neutral foreground tile.
    enum IconStyle { case accent, neutral, card }

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The first visible item, so a resize keeps it on screen when the page size changes.
    @State private var firstItem = 0
    @State private var slide: CGFloat = 50
    let title: LocalizedStringKey
    let symbol: String
    let items: [Item]
    let width: CGFloat
    let rows: Int
    let minimumCardWidth: CGFloat
    let rowSpacing: CGFloat
    let cardHeight: (CGFloat) -> CGFloat
    let play: (() -> Void)?
    let iconStyle: IconStyle
    let card: (Item) -> Card

    init(title: LocalizedStringKey, symbol: String, items: [Item], width: CGFloat, rows: Int = 2,
         minimumCardWidth: CGFloat = 180, rowSpacing: CGFloat = 32,
         cardHeight: @escaping (CGFloat) -> CGFloat = { $0 + 68 }, play: (() -> Void)? = nil,
         iconStyle: IconStyle = .accent, @ViewBuilder card: @escaping (Item) -> Card) {
        self.title = title
        self.symbol = symbol
        self.items = items
        self.width = width
        self.rows = rows
        self.minimumCardWidth = minimumCardWidth
        self.rowSpacing = rowSpacing
        self.cardHeight = cardHeight
        self.play = play
        self.iconStyle = iconStyle
        self.card = card
    }

    var body: some View {
        let layout = PagedCarouselPage(width: width, itemCount: items.count, firstItem: firstItem, rows: rows,
                                       minimumCardWidth: minimumCardWidth)
        let height = cardHeight(layout.cardWidth)
        VStack(alignment: .leading, spacing: 24) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: iconStyle == .card ? .top : .center, spacing: 12) {
                    heading
                    if play != nil { playButton }
                    Spacer(minLength: 8)
                    controls(layout)
                }
                VStack(alignment: .leading) {
                    heading
                    HStack {
                        if play != nil { playButton }
                        controls(layout)
                    }
                }
            }
            ZStack(alignment: .topLeading) {
                CarouselCardLayout(page: layout, cardHeight: height, rowSpacing: rowSpacing) {
                    ForEach(items[layout.itemRange]) { item in
                        card(item)
                    }
                }
                .animation(nil, value: width)
                // Only explicit paging replaces the page; wrapping preserves each card's identity.
                .id(firstItem)
                .transition(.asymmetric(insertion: .offset(x: slide).combined(with: .opacity),
                                        removal: .offset(x: -slide).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
        .animation(nil, value: width)
        .onChange(of: items.count) { firstItem = 0 }
    }

    @ViewBuilder private var heading: some View {
        if iconStyle == .card {
            CardHeading(title: title, symbol: symbol)
        } else {
            HStack(spacing: 12) {
                let accent = iconStyle == .accent
                Image(systemName: symbol)
                    .font(.system(size: 18))
                    .foregroundStyle(accent ? palette.accent : palette.text.opacity(0.8))
                    .frame(width: 36, height: 36)
                    .background(accent ? palette.accent.opacity(0.1) : palette.text.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: accent ? 12 : 8))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    private var playButton: some View {
        Button { play?() } label: {
            HStack(spacing: 8) {
                Image(systemName: "play.fill")
                    .font(.system(size: 10))
                    .frame(width: 12)
                    .accessibilityHidden(true)
                Text("player.play")
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 12)
            .frame(height: 24)
        }
        .buttonStyle(CarouselButtonStyle(accentOnHover: true))
    }

    private func controls(_ layout: PagedCarouselPage) -> some View {
        CarouselPageControls(page: layout.page, pageCount: layout.pageCount, change: changePage)
    }

    private func changePage(to destination: Int) {
        let layout = PagedCarouselPage(width: width, itemCount: items.count, firstItem: firstItem, rows: rows,
                                       minimumCardWidth: minimumCardWidth)
        let page = min(max(0, destination), max(0, layout.pageCount - 1))
        guard page != layout.page else { return }
        let target = page * layout.capacity
        let direction: CGFloat = page > layout.page ? 50 : -50
        let animation: Animation? = reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.5)
        guard direction != slide else {
            withAnimation(animation) { firstItem = target }
            return
        }
        // A removed page keeps the transition from its last render. Render the visible page with
        // the new direction first so it leaves the opposite way the new page enters (desktop
        // `slide-next` / `slide-prev`), even when the user reverses direction.
        slide = direction
        DispatchQueue.main.async {
            withAnimation(animation) { firstItem = target }
        }
    }
}

struct CardHeading: View {
    @Environment(\.themePalette) private var palette
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.headline.weight(.semibold))
            .foregroundStyle(palette.muted)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct CarouselCardLayout: Layout {
    let page: PagedCarouselPage
    let cardHeight: CGFloat
    let rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: page.height(cardHeight: cardHeight, rowSpacing: rowSpacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            let frame = page.frame(at: index, cardHeight: cardHeight, rowSpacing: rowSpacing)
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

struct PagedCarouselPage {
    static let gap: CGFloat = 24
    let cardWidth: CGFloat
    /// Rows on every page. A single page uses only the rows its items fill.
    let rows: Int
    let capacity: Int
    let pageCount: Int
    let page: Int
    /// Item ranges of the current page, one per row, filled left to right then top to bottom.
    let rowRanges: [Range<Int>]

    /// Pages hold `capacity` items without repeating any; the last page may be partly empty.
    init(width: CGFloat, itemCount: Int, page requestedPage: Int, rows: Int = 2, minimumCardWidth: CGFloat = 180) {
        let available = max(1, width)
        let columns = max(1, Int((available + Self.gap) / (max(1, minimumCardWidth) + Self.gap)))
        cardWidth = (available - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)
        // Fewer rows are needed only when everything fits on one page; then pageCount is 1.
        self.rows = min(max(1, rows), max(1, (itemCount + columns - 1) / columns))
        capacity = columns * self.rows
        pageCount = (itemCount + capacity - 1) / capacity
        page = min(max(0, requestedPage), max(0, pageCount - 1))
        let start = page * capacity
        let end = min(start + capacity, itemCount)
        rowRanges = stride(from: start, to: end, by: columns).map { $0..<min($0 + columns, end) }
    }

    /// The page containing `firstItem`, which keeps the visible items in view after a resize.
    init(width: CGFloat, itemCount: Int, firstItem: Int, rows: Int = 2, minimumCardWidth: CGFloat = 180) {
        let probe = Self(width: width, itemCount: itemCount, page: 0, rows: rows, minimumCardWidth: minimumCardWidth)
        self.init(width: width, itemCount: itemCount, page: max(0, firstItem) / probe.capacity, rows: rows,
                  minimumCardWidth: minimumCardWidth)
    }

    var itemRange: Range<Int> {
        let start = rowRanges.first?.lowerBound ?? 0
        return start..<(rowRanges.last?.upperBound ?? start)
    }

    func frame(at index: Int, cardHeight: CGFloat, rowSpacing: CGFloat) -> CGRect {
        let columns = capacity / rows
        return CGRect(x: CGFloat(index % columns) * (cardWidth + Self.gap),
                      y: CGFloat(index / columns) * (cardHeight + rowSpacing),
                      width: cardWidth, height: cardHeight)
    }

    func height(cardHeight: CGFloat, rowSpacing: CGFloat) -> CGFloat {
        CGFloat(rows) * cardHeight + CGFloat(rows - 1) * rowSpacing
    }
}
