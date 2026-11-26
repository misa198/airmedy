import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings › Mobile devices (desktop `MobileDevicesSettings.vue`): pairing QR, a 30-second
/// discovery broadcast and the trusted device list. Online devices open Library Sync.
struct MobileDevicesSettingsView: View {
    @Environment(\.themePalette) private var palette
    @State private var model: MobileDevicesModel
    @State private var syncDevice: String?
    private let pairing: PairingService
    private let sync: MobileLibrarySyncService
    private let library: LibraryService
    private let playlists: PlaylistService

    init(pairing: PairingService, sync: MobileLibrarySyncService, library: LibraryService, playlists: PlaylistService) {
        _model = State(initialValue: MobileDevicesModel(pairing: pairing, sync: sync))
        self.pairing = pairing
        self.sync = sync
        self.library = library
        self.playlists = playlists
    }

    var body: some View {
        Group {
            if let syncDevice {
                MobileLibrarySyncView(deviceID: syncDevice, pairing: pairing, sync: sync, library: library,
                                      playlists: playlists) { self.syncDevice = nil }
            } else {
                devicesPage
            }
        }
        .task { await model.observePairing() }
        .task { await model.observeSync() }
        .alert("common.error", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("common.ok") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
    }

    private var devicesPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                if model.status.running {
                    SettingsSection("settings.mobile_pairing.scan_title", symbol: "wifi") {
                        PairingScanCard(model: model)
                    }
                    SettingsSection("common.mobile_pairing_broadcast.title", symbol: "dot.radiowaves.left.and.right") {
                        PlaybackSettingCard { broadcastCard }
                    }
                } else if model.loaded {
                    SettingsSection("settings.mobile_pairing.connection_title", symbol: "wifi.exclamationmark") {
                        PlaybackSettingCard { unavailableCard }
                    }
                }
                SettingsSection("settings.mobile_pairing.trusted_title", symbol: "checkmark.shield") {
                    PlaybackSettingCard { trustedDevices }
                }
            }
            .settingsPageLayout()
        }
        .accessibilityIdentifier("settings.mobile_devices")
    }

    private var broadcastCard: some View {
        HStack(spacing: 16) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int((model.status.broadcastUntil?.timeIntervalSince(context.date) ?? 0).rounded(.up)))
                VStack(alignment: .leading, spacing: 8) {
                    if model.status.isBroadcasting {
                        Text("common.mobile_pairing_broadcast.broadcasting_desc \(remaining)")
                        Label("common.mobile_pairing_broadcast.broadcasting", systemImage: "circle.fill")
                            .labelStyle(BroadcastLabelStyle())
                            .foregroundStyle(palette.text)
                    } else {
                        Text("common.mobile_pairing_broadcast.description")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                model.status.isBroadcasting ? model.stopBroadcast() : model.startBroadcast()
            } label: {
                Label(model.status.isBroadcasting ? "common.mobile_pairing_broadcast.stop" : "common.mobile_pairing_broadcast.start",
                      systemImage: model.status.isBroadcasting ? "xmark" : "dot.radiowaves.left.and.right")
            }
            .buttonStyle(SettingsActionStyle(primary: !model.status.isBroadcasting, weight: .regular))
            .disabled(model.actionPending)
            .accessibilityIdentifier("settings.mobile_pairing.broadcast")
        }
        .padding(20)
    }

    private var unavailableCard: some View {
        HStack(spacing: 16) {
            Text("settings.mobile_pairing.unavailable")
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("settings.mobile_pairing.retry") { model.retry() }
                .buttonStyle(SettingsActionStyle(primary: true))
                .disabled(model.actionPending)
                .accessibilityIdentifier("settings.mobile_pairing.retry")
        }
        .padding(20)
    }

    @ViewBuilder private var trustedDevices: some View {
        if model.devices.isEmpty {
            Text("settings.mobile_pairing.no_devices")
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ForEach(Array(model.devices.enumerated()), id: \.element.id) { index, device in
                if index > 0 { PlaybackSettingDivider() }
                TrustedDeviceRow(device: device, plan: model.plans[device.deviceID],
                                 revoking: model.revoking == device.deviceID,
                                 open: { syncDevice = device.deviceID }, revoke: { model.revoke(device.deviceID) })
            }
        }
    }
}

private struct PairingScanCard: View {
    @Environment(\.themePalette) private var palette
    @State private var copyFeedbackID: UUID?
    let model: MobileDevicesModel

    var body: some View {
        let feedbackID = copyFeedbackID

        PlaybackSettingCard {
            instructions
            PlaybackSettingDivider()
            if let uri = model.pairingURI {
                let code = pairingCode(uri: uri)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        addresses.frame(minWidth: 215)
                        code.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(spacing: 0) {
                        addresses
                        PlaybackSettingDivider()
                        code
                    }
                }
            } else {
                addresses
            }
        }
        .onChange(of: model.pairingURI) { copyFeedbackID = nil }
        .task(id: feedbackID) {
            guard let feedbackID else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, copyFeedbackID == feedbackID else { return }
            copyFeedbackID = nil
        }
    }

    private func pairingCode(uri: String) -> some View {
        let copied = copyFeedbackID != nil

        return VStack(spacing: 12) {
            heading("settings.mobile_pairing.scan_title")
            if let image = PairingQRCode.image(for: uri) {
                Image(image, scale: 1, label: Text("settings.mobile_pairing.scan_title"))
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 148, height: 148)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("settings.mobile_pairing.qr")
            }
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                copyFeedbackID = pasteboard.setString(uri, forType: .string) ? UUID() : nil
            } label: {
                Label(copied ? "settings.remote.copied" : "settings.remote.copy",
                      systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(SettingsActionStyle())
            .accessibilityIdentifier("settings.mobile_pairing.copy_link")
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    private var instructions: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("settings.mobile_pairing.scan_desc")
                Link(destination: URL(string: "https://airmedy.pages.dev/faq/mobile-sync")!) {
                    Label("settings.mobile_pairing.sync_help", systemImage: "questionmark.circle")
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("common.refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                .labelStyle(.iconOnly)
                .imageScale(.medium)
                .padding(8)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
                .disabled(model.refreshing)
        }
        .foregroundStyle(palette.muted)
        .padding(20)
    }

    private var addresses: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("settings.remote.access_urls")
            if model.status.addresses.isEmpty {
                Text("settings.mobile_pairing.no_addresses")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
            } else {
                VStack(spacing: 8) {
                    ForEach(model.status.addresses) { address in
                        addressRow(address)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("settings.mobile_pairing.address"))
                .accessibilityIdentifier("settings.mobile_pairing.address")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private func addressRow(_ address: LocalNetworkAddress) -> some View {
        let selected = model.selectedAddress == address.ip
        let shape = RoundedRectangle(cornerRadius: 12)

        return Button {
            model.selectedAddress = address.ip
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    switch address.kind {
                    case .wifi: Label("settings.remote.interface_wifi", systemImage: "wifi")
                    case .ethernet: Label("settings.remote.interface_ethernet", systemImage: "ethernetport")
                    case .vpn: Label("settings.remote.interface_vpn", systemImage: "network.badge.shield.half.filled")
                    case .linkLocal: Label("settings.remote.interface_link_local", systemImage: "cable.connector")
                    case .other: Label { Text(verbatim: address.interface) } icon: { Image(systemName: "network") }
                    }
                }
                .foregroundStyle(palette.muted)

                HStack(spacing: 6) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : palette.muted)
                        .accessibilityHidden(true)
                    Text(verbatim: address.ip)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.text)
                }
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(palette.text.opacity(selected ? 0.04 : 0.025), in: shape)
            .overlay(shape.strokeBorder(palette.text.opacity(selected ? 0.24 : 0.045)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(address.interface)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(palette.text)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct BroadcastLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 6)).foregroundStyle(Color.accentColor).symbolEffect(.pulse)
            configuration.title
        }
    }
}

private struct TrustedDeviceRow: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var menuOpen = false
    let device: TrustedMobileDevice
    let plan: MobileSyncPlan?
    let revoking: Bool
    let open: () -> Void
    let revoke: () -> Void

    private var syncing: Bool { plan?.isActive == true }

    private var menuItems: [LiquidGlassContextMenu.Item] {
        [.init(title: "common.delete", icon: "trash", isEnabled: !revoking && !syncing,
               role: .destructive, action: revoke)]
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: "iphone")
                        .font(.system(size: 15))
                        .foregroundStyle(palette.muted)
                        .frame(width: 36, height: 36)
                        .background(palette.text.opacity(0.06), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(verbatim: device.displayName)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            OnlineBadge(online: device.online)
                        }
                        Text(verbatim: ([MobilePairingPolicy.platformLabel(device.platform)] + (device.appVersion.map { [$0] } ?? [])
                                        + [device.fingerprint]).joined(separator: " · "))
                        if let incompatibility = device.incompatibility {
                            Label(incompatibility == .mobileOutdated ? "settings.mobile_pairing.update_mobile"
                                                                     : "settings.mobile_pairing.update_desktop",
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.warning)
                                .accessibilityIdentifier("settings.mobile_device.incompatible")
                        }
                        lastSynced
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!device.online)
            .accessibilityHint(Text(device.online ? "mobile_sync.title" : "mobile_sync.offline_desc"))
            .accessibilityIdentifier("settings.mobile_device.\(device.deviceID)")

            if revoking {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    menuOpen = true
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .background(palette.text.opacity(0.06), in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("track_table.actions")
                .liquidGlassMenuPopover(isPresented: $menuOpen, items: menuItems)
            }
        }
        .padding(20)
    }

    @ViewBuilder private var lastSynced: some View {
        if let date = plan?.lastCompletedAt {
            Text("settings.mobile_pairing.last_synced \(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)))")
        } else {
            Text(syncing ? "settings.sync.syncing" : "settings.mobile_pairing.never_synced")
        }
    }
}

struct OnlineBadge: View {
    @Environment(\.themePalette) private var palette
    let online: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle().frame(width: 4, height: 4)
            Text(online ? "settings.mobile_pairing.online" : "settings.mobile_pairing.offline")
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(online ? palette.online : palette.muted)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background((online ? palette.online : palette.muted).opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// QR with high error correction and the app icon in the centre, like the desktop code.
enum PairingQRCode {
    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "H"
        guard let code = filter.outputImage else { return nil }
        let scale = 8.0
        let scaled = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let base = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let size = base.width
        guard let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return base }
        canvas.interpolationQuality = .none
        canvas.draw(base, in: CGRect(x: 0, y: 0, width: size, height: size))
        let iconSide = CGFloat(size) * 0.24
        let frame = CGRect(x: (CGFloat(size) - iconSide) / 2, y: (CGFloat(size) - iconSide) / 2, width: iconSide, height: iconSide)
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        canvas.fill(frame.insetBy(dx: -CGFloat(scale), dy: -CGFloat(scale)))
        if let icon = NSApp?.applicationIconImage?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            canvas.interpolationQuality = .high
            canvas.draw(icon, in: frame)
        }
        return canvas.makeImage() ?? base
    }
}
