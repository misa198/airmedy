import SwiftUI

struct AppModal<Content: View, Actions: View, HeaderTrailing: View>: View {
    @Environment(\.themePalette) private var palette
    let title: LocalizedStringKey
    var width: CGFloat = 460
    var titleSymbol: String?
    var dividesSections = false
    let headerTrailing: HeaderTrailing
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    init(title: LocalizedStringKey, width: CGFloat = 460, titleSymbol: String? = nil, dividesSections: Bool = false,
         @ViewBuilder headerTrailing: () -> HeaderTrailing = { EmptyView() },
         @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.width = width
        self.titleSymbol = titleSymbol
        self.dividesSections = dividesSections
        self.headerTrailing = headerTrailing()
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dividesSections ? 0 : 16) {
            header
            if dividesSections { divider }
            content
            if dividesSections { divider }
            HStack(spacing: 12) {
                actions
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .foregroundStyle(palette.text)
            .padding(dividesSections ? 16 : 0)
        }
        .multilineTextAlignment(.leading)
        .padding(dividesSections ? 0 : 24)
        .frame(width: width)
        .foregroundStyle(palette.text)
        .presentationBackground(palette.surface)
        .preferredColorScheme(palette.theme.colorScheme)
    }

    private var header: some View {
        HStack(spacing: 16) {
            Group {
                if let titleSymbol {
                    Label(title, systemImage: titleSymbol)
                } else {
                    Text(title)
                }
            }
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            headerTrailing
        }
        .padding(dividesSections ? 16 : 0)
    }

    private var divider: some View {
        Rectangle().fill(palette.separator).frame(height: 1)
    }
}

struct AppDialog<Content: View>: View {
    let title: LocalizedStringKey
    let cancelLabel: LocalizedStringKey
    let confirmLabel: LocalizedStringKey
    let isConfirmDisabled: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @ViewBuilder let content: Content

    init(title: LocalizedStringKey, cancelLabel: LocalizedStringKey = "common.cancel",
         confirmLabel: LocalizedStringKey = "common.ok", isConfirmDisabled: Bool = false,
         onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.cancelLabel = cancelLabel
        self.confirmLabel = confirmLabel
        self.isConfirmDisabled = isConfirmDisabled
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self.content = content()
    }

    var body: some View {
        AppModal(title: title) {
            content
        } actions: {
            AppButton(title: cancelLabel, role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            AppButton(title: confirmLabel, prominent: true, action: onConfirm)
                .keyboardShortcut(.defaultAction)
                .disabled(isConfirmDisabled)
        }
    }
}
