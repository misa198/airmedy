import AVFoundation
import CoreImage
import PhotosUI
import SharedLogic
import SwiftUI
import UIKit

/// Scans the desktop's pairing QR. Only codes the shared parser accepts close the sheet.
struct PairingScannerSheet: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.airmedyColors) private var colors
    @State private var authorization = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var selectedImage: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("sync_scan_description")
                    .font(.subheadline)
                    .foregroundStyle(colors.textMuted)
                    .multilineTextAlignment(.center)
                scanner
                    .frame(maxWidth: 360)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(colors.borderGlass, lineWidth: 1)
                    }
                Text("sync_scan_hint")
                    .font(.footnote)
                    .foregroundStyle(colors.textMuted)
                VStack(spacing: 12) {
                    PhotosPicker(selection: $selectedImage, matching: .images) {
                        Text("sync_select_qr_image")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("sync.chooseQrImage")
                    Button {
                        let link = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        onCode(link)
                    } label: {
                        Text("sync_paste_link")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("sync.pasteLink")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(colors.textMain)
                .frame(maxWidth: 360)
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background)
            .navigationTitle(Text("sync_scan_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel") { dismiss() }
                }
            }
            .onChange(of: selectedImage) { _, item in
                guard let item else { return }
                selectedImage = nil
                Task {
                    let data = try? await item.loadTransferable(type: Data.self)
                    // An image without a QR still reports the invalid-code error after closing.
                    onCode(data.flatMap(pairingCode(inImage:)) ?? "")
                }
            }
            .task {
                if authorization == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                    authorization = AVCaptureDevice.authorizationStatus(for: .video)
                }
            }
        }
        .accessibilityIdentifier("sync.scanner")
    }

    @ViewBuilder
    private var scanner: some View {
        switch authorization {
        case .authorized:
            QRCodeScannerView { code in
                guard PairingQrParser.shared.parse(raw: code) is DesktopDiscovery else { return false }
                onCode(code)
                return true
            }
        case .notDetermined:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(colors.card)
        default:
            VStack(spacing: 12) {
                Image(systemName: "camera.fill")
                    .font(.largeTitle)
                    .foregroundStyle(colors.textMuted)
                    .accessibilityHidden(true)
                Text("sync_camera_required")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(colors.textMain)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: url) { Text("sync_local_network_settings") }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.card)
        }
    }
}

/// A camera preview that reports QR payloads until `onCode` accepts one.
private struct QRCodeScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Bool

    func makeUIViewController(context: Context) -> QRCodeScannerController {
        QRCodeScannerController(onCode: onCode)
    }

    func updateUIViewController(_ controller: QRCodeScannerController, context: Context) {}
}

private final class QRCodeScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onCode: (String) -> Bool
    private let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "me.misa198.airmedy.qr-scanner")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var accepted = false

    init(onCode: @escaping (String) -> Bool) {
        self.onCode = onCode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else { return }
        captureSession.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(output) else { return }
        captureSession.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: captureSession)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        previewLayer = preview
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        nonisolated(unsafe) let session = captureSession
        sessionQueue.async { if !session.isRunning { session.startRunning() } }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        nonisolated(unsafe) let session = captureSession
        sessionQueue.async { if session.isRunning { session.stopRunning() } }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        let codes = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        MainActor.assumeIsolated {
            guard !accepted else { return }
            for code in codes where onCode(code) {
                accepted = true
                nonisolated(unsafe) let session = captureSession
                sessionQueue.async { session.stopRunning() }
                return
            }
        }
    }
}

/// The first QR payload in an image that the shared parser accepts, else the first QR payload.
private func pairingCode(inImage data: Data) -> String? {
    guard let image = CIImage(data: data),
          let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                    options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return nil }
    let codes = detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    return codes.first { PairingQrParser.shared.parse(raw: $0) is DesktopDiscovery } ?? codes.first
}
