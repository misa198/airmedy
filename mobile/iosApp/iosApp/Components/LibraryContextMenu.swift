import SwiftUI
import UIKit

/// A hosted SwiftUI control with a native menu so the lift can use a transparent background.
struct LibraryContextMenu<Source: View, Preview: View>: UIViewControllerRepresentable {
    @Environment(\.self) private var environment

    let items: () -> [LibraryMenuItem]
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
        context.coordinator.menu = { [items, preview] in
            let children = items()
            guard !children.isEmpty else { return nil }
            let elements = children.map { $0.nativeElement(colorScheme: environment.colorScheme) }
            let configuration = UIContextMenuConfiguration(identifier: UUID() as NSUUID) {
                Self.previewController(preview(), environment: environment)
            } actionProvider: { _ in
                UIMenu(children: elements)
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
    case section([LibraryMenuItem])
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
        case .section(let children):
            return UIMenu(options: .displayInline, children: children.map { $0.nativeElement(colorScheme: colorScheme) })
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
            case .section(let children):
                Section { LibraryMenuItems(items: children) }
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
