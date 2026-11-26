import SwiftUI

struct StorageStartupView: View {
    let error: String?
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            if let error {
                Label("storage.failed", systemImage: "externaldrive.badge.exclamationmark")
                    .font(.headline)
                Text("storage.recovery").multilineTextAlignment(.center)
                Text(verbatim: error)
                    .font(.caption)
                    .textSelection(.enabled)
                Button("storage.retry", action: retry)
                    .accessibilityIdentifier("storage.retry")
            } else {
                ProgressView("storage.loading")
            }
        }
        .padding(32)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(error == nil ? "storage.loading" : "storage.failed")
    }
}
