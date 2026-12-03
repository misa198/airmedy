import SwiftUI
import UIKit

struct LibraryBrowseView<Status: View, Rows: View>: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var query: String
    let trackIDs: [String]
    let indexEntries: [LibraryIndexEntry]
    @ViewBuilder let status: () -> Status
    @ViewBuilder let rows: () -> Rows

    @ScaledMetric(relativeTo: .body) private var searchHeight = 44.0
    @State private var didSetInitialPosition = false
    @State private var initialPositionReady = false
    @State private var searchInViewport = false
    @State private var scrolledPastPlaybackActions = false
    @State private var searchDrag = LibrarySearchDrag()
    @FocusState private var searchFocused: Bool

    var body: some View {
        ScrollViewReader { scroll in
            scrollContent(scroll: scroll)
                .overlay(alignment: .trailing) {
                    if !indexEntries.isEmpty {
                        LibraryIndex(entries: indexEntries) { id in
                            searchFocused = false
                            scroll.scrollTo(id, anchor: .top)
                        }
                        .ignoresSafeArea(.container, edges: .bottom)
                    }
                }
        }
        .background(colors.background)
        .toolbarBackgroundVisibility(scrolledPastPlaybackActions ? .automatic : .hidden, for: .navigationBar)
    }

    private func scrollContent(scroll: ScrollViewProxy) -> some View {
        GeometryReader { viewport in
            ScrollView {
                LazyVStack(spacing: 0) {
                    searchField
                        .frame(height: max(44, searchHeight))
                        .padding(.top, 8)
                        .mask {
                            GeometryReader { field in
                                let covered = viewport.frame(in: .global).minY - field.frame(in: .global).minY
                                Rectangle().padding(.top, min(max(covered, 0), field.size.height))
                            }
                        }
                        .allowsHitTesting(initialPositionReady && searchInViewport)
                        .accessibilityHidden(!initialPositionReady || !searchInViewport)
                        .id(HeaderRow.search)

                    VStack(spacing: 0) {
                        if trackIDs.isEmpty {
                            status().frame(maxWidth: .infinity)
                        } else {
                            LibraryPlaybackActions(trackIDs: trackIDs).padding(.vertical, 8)
                        }
                    }
                    .accessibilityAction(named: Text("library_search")) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            scroll.scrollTo(HeaderRow.search, anchor: .top)
                        }
                    }
                    .id(HeaderRow.results)

                    rows()
                }
                .padding(.horizontal, 16)
                .frame(minHeight: viewport.size.height + searchSlotHeight, alignment: .top)
            }
            .scrollTargetBehavior(LibrarySearchSnap(drag: searchDrag, slotHeight: searchSlotHeight,
                                                         searchActive: !query.isEmpty || searchFocused))
            .scrollBounceBehavior(.always)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .scrollEdgeEffectHidden(!scrolledPastPlaybackActions, for: .top)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.containerSize.height > 0 && geometry.contentSize.height >= geometry.containerSize.height
            } action: { _, laidOut in
                guard laidOut, !didSetInitialPosition else { return }
                didSetInitialPosition = true
                scroll.scrollTo(HeaderRow.results, anchor: .top)
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting {
                    let offset = context.geometry.contentOffset.y + context.geometry.contentInsets.top
                    searchDrag.offset = offset
                    searchDrag.startedOpen = offset < searchSlotHeight / 2
                    searchDrag.isActive = true
                } else if phase == .idle || phase == .animating {
                    searchDrag.isActive = false
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                searchDrag.offset = offset
                if !initialPositionReady, offset >= searchSlotHeight - 1 {
                    initialPositionReady = true
                }

                let searchVisible = offset < searchSlotHeight - 1
                if searchInViewport != searchVisible {
                    searchInViewport = searchVisible
                }

                let scrolled = offset > searchSlotHeight + 1
                if scrolledPastPlaybackActions != scrolled {
                    scrolledPastPlaybackActions = scrolled
                }
            }
            .opacity(initialPositionReady ? 1 : 0)
        }
    }

    private var searchSlotHeight: CGFloat { max(44, searchHeight) + 8 }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(colors.textMuted)
                .accessibilityHidden(true)
            TextField("library_search", text: $query)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { searchFocused = false }

            if !query.isEmpty {
                Button("text_field_clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(colors.textMuted)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 0)
        .frame(minHeight: 44)
        .background(colors.navigationActive, in: Capsule())
    }

    private enum HeaderRow {
        case search, results
    }
}

final class LibrarySearchDrag {
    var offset: CGFloat = 0
    var startedOpen = false
    var isActive = false
}

struct LibrarySearchSnap: ScrollTargetBehavior {
    let drag: LibrarySearchDrag
    let slotHeight: CGFloat
    let searchActive: Bool

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard drag.isActive, !searchActive else { return }
        if drag.offset < slotHeight {
            let open = Self.opens(offset: drag.offset, slotHeight: slotHeight, wasOpen: drag.startedOpen)
            target.rect.origin.y = open ? 0 : slotHeight
        } else if target.rect.minY < slotHeight {
            target.rect.origin.y = slotHeight
        }
    }

    static func opens(offset: CGFloat, slotHeight: CGFloat, wasOpen: Bool) -> Bool {
        let dragDistance = wasOpen ? offset : slotHeight - offset
        return dragDistance >= 48 ? !wasOpen : wasOpen
    }
}

private struct LibraryIndex: View {
    let entries: [LibraryIndexEntry]
    let jump: (String) -> Void
    @Environment(\.airmedyColors) private var colors
    @State private var lastDraggedIndex: Int?
    @State private var feedback = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        GeometryReader { geometry in
            let rowHeight = min(16, geometry.size.height / CGFloat(entries.count))

            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    Button { jump(entry.targetID) } label: {
                        Text(verbatim: entry.label)
                            .font(.caption2.weight(.semibold))
                            .minimumScaleFactor(0.65)
                            .frame(maxWidth: .infinity)
                            .frame(height: rowHeight)
                            .contentShape(.rect)
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(colors.primary)
            .contentShape(.rect)
            .highPriorityGesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard rowHeight > 0 else { return }
                    let index = min(max(Int(value.location.y / rowHeight), 0), entries.count - 1)
                    guard index != lastDraggedIndex else { return }
                    if lastDraggedIndex != nil {
                        feedback.impactOccurred()
                    }
                    feedback.prepare()
                    lastDraggedIndex = index
                    jump(entries[index].targetID)
                }
                .onEnded { _ in lastDraggedIndex = nil })
            .frame(maxHeight: .infinity)
        }
        .frame(width: 20)
    }
}
