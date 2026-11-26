import SwiftUI

/// Desktop `MobilePairingDialog.vue`: a verified, untrusted mobile asks to pair. Declining
/// or dismissing answers `rejected`; the fingerprint lets the user compare with the phone.
struct PairingRequestModal: View {
    @Environment(\.themePalette) private var palette
    let request: PendingPairingRequest
    let model: PairingPromptModel

    var body: some View {
        AppModal(title: "settings.mobile_pairing.request_title") {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "iphone")
                        .font(.system(size: 18))
                        .foregroundStyle(palette.accentForeground)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: request.displayName)
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                        Text(verbatim: MobilePairingPolicy.platformLabel(request.platform))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.text.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))

                Text("settings.mobile_pairing.request_desc")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Label("settings.mobile_pairing.fingerprint", systemImage: "checkmark.shield")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                    Text(verbatim: request.fingerprint)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("pairing.fingerprint")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.text.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
            }
        } actions: {
            AppButton(title: "settings.mobile_pairing.decline", role: .cancel) { model.respond(false) }
                .keyboardShortcut(.cancelAction)
                .disabled(model.responding)
                .accessibilityIdentifier("pairing.decline")
            AppButton(title: "settings.mobile_pairing.accept", prominent: true) { model.respond(true) }
                .keyboardShortcut(.defaultAction)
                .disabled(model.responding)
                .accessibilityIdentifier("pairing.accept")
        }
        .interactiveDismissDisabled(model.responding)
    }
}
