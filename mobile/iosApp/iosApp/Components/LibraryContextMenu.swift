import SwiftUI
import UIKit

/// A hosted SwiftUI control with a native menu so the lift can use a transparent background.
struct LibraryContextMenu<Source: View, Preview: View>: UIViewControllerRepresentable {
    @Environment(\.self) private var environment

    var items: () -> [LibraryMenuItem] = { [] }
    var deferredItems: (() async -> [LibraryMenuItem])? = nil
    @ViewBuilder let source: () -> Source
    @ViewBuilder let preview: () -> Preview

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIHostingController<Hosted<Source>> {
        let controller = UIHostingController(rootView: Hosted(content: source(), environment: environment))
        controller.view.backgroundColor = .clear
        controller.view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<Hosted<Source>>, context: Context) {
        controller.rootView = Hosted(content: source(), environment: environment)
        let environment = environment
        let coordinator = context.coordinator
        coordinator.menu = { [weak coordinator, items, deferredItems, preview] in
            let children: [UIMenuElement]
            if let deferredItems {
                children = [UIDeferredMenuElement.uncached { completion in
                    guard let coordinator else { completion([]); return }
                    coordinator.loadItems {
                        let items = await deferredItems()
                        completion(Task.isCancelled ? [] : items.map {
                            $0.nativeElement(colorScheme: environment.colorScheme)
                        })
                    }
                }]
            } else {
                children = items().map { $0.nativeElement(colorScheme: environment.colorScheme) }
            }
            guard !children.isEmpty else { return nil }
            let configuration = UIContextMenuConfiguration(identifier: UUID() as NSUUID) {
                Self.previewController(preview(), environment: environment)
            } actionProvider: { _ in
                UIMenu(children: children)
            }
            configuration.preferredMenuElementOrder = .fixed
            return configuration
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: UIHostingController<Hosted<Source>>,
                      context: Context) -> CGSize? {
        uiViewController.sizeThatFits(in: proposal.replacingUnspecifiedDimensions(by: UIView.layoutFittingExpandedSize))
    }

    struct Hosted<Content: View>: View {
        let content: Content
        let environment: EnvironmentValues

        var body: some View { content.environment(\.self, environment) }
    }

    private static func previewController(_ preview: Preview, environment: EnvironmentValues) -> UIViewController {
        let surface = environment.airmedyColors.card
        let controller = UIHostingController(rootView: Hosted(content: preview.background(surface), environment: environment))
        controller.view.backgroundColor = UIColor(surface)
        controller.preferredContentSize = controller.sizeThatFits(in: UIView.layoutFittingExpandedSize)
        return controller
    }

    final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var menu: (() -> UIContextMenuConfiguration?)?
        private var itemsTask: Task<Void, Never>?

        func loadItems(_ load: @escaping @MainActor () async -> Void) {
            itemsTask?.cancel()
            itemsTask = Task { await load() }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                    animator: (any UIContextMenuInteractionAnimating)?) {
            itemsTask?.cancel()
            itemsTask = nil
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
            -> UIContextMenuConfiguration? {
            menu?()
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                    highlightPreviewForItemWithIdentifier identifier: any NSCopying)
            -> UITargetedPreview? {
            interaction.view.flatMap { $0.window == nil ? nil : transparentMenuPreview(for: $0) }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                    dismissalPreviewForItemWithIdentifier identifier: any NSCopying)
            -> UITargetedPreview? {
            interaction.view.flatMap { $0.window == nil ? nil : transparentMenuPreview(for: $0) }
        }
    }
}

@MainActor
func transparentMenuPreview(for view: UIView) -> UITargetedPreview {
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    return UITargetedPreview(view: view, parameters: parameters)
}

enum LibraryMenuItem {
    case action(title: String, symbol: String? = nil, destructive: Bool = false, perform: () -> Void)
    /// A selectable option; a selected one shows the native checkmark.
    case option(title: String, selected: Bool, perform: () -> Void)
    case section([LibraryMenuItem], title: String? = nil)
    case submenu(title: String, symbol: String, children: [LibraryMenuItem])

    @MainActor
    func nativeElement(colorScheme: ColorScheme) -> UIMenuElement {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        switch self {
        case .action(let title, let symbol, let destructive, let perform):
            let color = destructive ? UIColor.systemRed : .label
            let image = symbol.flatMap { UIImage(systemName: $0) }?
                .withTintColor(color.resolvedColor(with: traits), renderingMode: .alwaysOriginal)
            return UIAction(title: title, image: image, attributes: destructive ? .destructive : []) { _ in perform() }
        case .option(let title, let selected, let perform):
            return UIAction(title: title, state: selected ? .on : .off) { _ in perform() }
        case .section(let children, let title):
            return UIMenu(title: title ?? "", options: .displayInline,
                          children: children.map { $0.nativeElement(colorScheme: colorScheme) })
        case .submenu(let title, let symbol, let children):
            let image = UIImage(systemName: symbol)?.withTintColor(UIColor.label.resolvedColor(with: traits),
                                                                  renderingMode: .alwaysOriginal)
            return UIMenu(title: title, image: image, children: children.map { $0.nativeElement(colorScheme: colorScheme) })
        }
    }
}

struct LibraryMenuItems: View {
    let items: [LibraryMenuItem]

    var body: some View {
        ForEach(items.indices, id: \.self) { index in
            switch items[index] {
            case .action(let title, let symbol, let destructive, let perform):
                Button(role: destructive ? .destructive : nil, action: perform) {
                    if let symbol {
                        Label {
                            Text(verbatim: title)
                        } icon: {
                            if destructive, let image = UIImage(systemName: symbol) {
                                Image(uiImage: image.withTintColor(.systemRed, renderingMode: .alwaysOriginal))
                                    .renderingMode(.original)
                            } else {
                                Image(systemName: symbol)
                            }
                        }
                    } else {
                        Text(verbatim: title)
                    }
                }
            case .option(let title, let selected, let perform):
                Button(action: perform) {
                    if selected {
                        Label { Text(verbatim: title) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: title)
                    }
                }
            case .section(let children, let title):
                if let title {
                    Section { LibraryMenuItems(items: children) } header: { Text(verbatim: title) }
                } else {
                    Section { LibraryMenuItems(items: children) }
                }
            case .submenu(let title, let symbol, let children):
                Menu {
                    LibraryMenuItems(items: children)
                } label: {
                    Label { Text(verbatim: title) } icon: { Image(systemName: symbol) }
                }
                .menuOrder(.fixed)
            }
        }
    }
}

extension LibraryMenuItem {
    static func action(_ title: LocalizedStringResource, _ symbol: String, locale: Locale, destructive: Bool = false,
                       perform: @escaping () -> Void) -> Self {
        var title = title
        title.locale = locale
        return .action(title: String(localized: title), symbol: symbol, destructive: destructive, perform: perform)
    }
}

/// A native menu button. Its items are built when the menu opens, so frequent SwiftUI updates
/// of the host (for example playback progress) never rebuild an open menu. When it has a glyph,
/// the button draws it itself so the native menu transition hides it and morphs from it.
struct LibraryMenuButton: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    struct Glyph: Equatable {
        var symbol: String
        var diameter: CGFloat
        /// The circle's leading offset in the button; it is centred vertically.
        var leadingInset: CGFloat
        var foreground: UIColor = .white
        var background: UIColor = .white.withAlphaComponent(0.15)
        /// A fixed symbol size; nil follows the body text style.
        var pointSize: CGFloat?
    }

    let accessibilityLabel: String
    var accessibilityIdentifier: String?
    var glyph: Glyph?
    let items: () -> [LibraryMenuItem]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> GlyphButton {
        let button = GlyphButton(type: .custom)
        button.backgroundColor = .clear
        button.showsMenuAsPrimaryAction = true
        // Keep the declared order when the menu opens upward, matching the long-press context menus.
        button.preferredMenuElementOrder = .fixed
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak coordinator] completion in
            guard let coordinator else { completion([]); return }
            let colorScheme = coordinator.colorScheme
            completion(coordinator.items().map { $0.nativeElement(colorScheme: colorScheme) })
        }])
        return button
    }

    func updateUIView(_ button: GlyphButton, context: Context) {
        context.coordinator.items = items
        context.coordinator.colorScheme = colorScheme
        button.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        button.isEnabled = isEnabled
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityIdentifier = accessibilityIdentifier
        guard button.glyph != glyph else { return }
        // Follow SwiftUI's transaction, so the circle moves with the surrounding layout.
        context.animate {
            button.glyph = glyph
            button.layoutIfNeeded()
        }
    }

    final class Coordinator {
        var items: () -> [LibraryMenuItem] = { [] }
        var colorScheme: ColorScheme = .light
    }

    final class GlyphButton: UIButton {
        private let circleView = UIView()
        private let glyphView = UIImageView()

        var glyph: Glyph? {
            didSet {
                guard glyph != oldValue else { return }
                applyGlyph()
            }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            circleView.isUserInteractionEnabled = false
            glyphView.isUserInteractionEnabled = false
            glyphView.contentMode = .center
            glyphView.adjustsImageSizeForAccessibilityContentSizeCategory = true
            addSubview(circleView)
            addSubview(glyphView)
            applyGlyph()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let glyph else { return }
            circleView.frame = CGRect(x: glyph.leadingInset, y: (bounds.height - glyph.diameter) / 2,
                                      width: glyph.diameter, height: glyph.diameter)
            circleView.layer.cornerRadius = glyph.diameter / 2
            glyphView.frame = circleView.frame
        }

        private func applyGlyph() {
            circleView.isHidden = glyph == nil
            glyphView.isHidden = glyph == nil
            guard let glyph else { return }
            circleView.backgroundColor = glyph.background
            glyphView.preferredSymbolConfiguration = glyph.pointSize.map {
                UIImage.SymbolConfiguration(pointSize: $0, weight: .semibold)
            } ?? UIImage.SymbolConfiguration(textStyle: .body).applying(UIImage.SymbolConfiguration(weight: .semibold))
            glyphView.image = UIImage(systemName: glyph.symbol)
            glyphView.tintColor = glyph.foreground
            setNeedsLayout()
        }
    }
}
