import AppKit
import Observation
import SwiftUI

/// Visibility owned by `TrayController`; the view animates between the two states.
@Observable
final class TrayPanelState {
    /// Drives the scale/fade transition.
    var presented = false
    /// False while the panel is ordered out, so marquee and slider timelines stop.
    var mounted = false
    /// Resolved panel theme: light, dark or black.
    var theme: AppTheme = .light
    var language: AppLanguage = .en
}

/// Desktop tray panel colors (`TrayColors` in `tray_panel_darwin.swift`).
struct TrayPanelPalette {
    /// Resolved light, dark or black.
    let theme: AppTheme

    private func color(_ light: UInt32, _ dark: UInt32, _ black: UInt32? = nil) -> Color {
        let value = theme == .light ? light : theme == .black ? (black ?? dark) : dark
        return Color(.sRGB, red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255, opacity: 1)
    }

    var title: Color { color(0x303030, 0xE6E6E6, 0xDFDFDF) }
    var artist: Color { color(0x707070, 0x858585, 0x686868) }
    var active: Color { color(0x181818, 0xFCFCFC) }
    var inactive: Color { color(0x777777, 0x9B9B9B, 0x878787) }
    var progress: Color { color(0x303030, 0xA3A3A3, 0x949494) }
    var unplayed: Color { color(0xDEDEDE, 0x393939, 0x232323) }
    var background: Color { theme == .black ? .black : Color(nsColor: .windowBackgroundColor) }
    var colorScheme: ColorScheme { theme == .light ? .light : .dark }
}

struct TrayPanelView: View {
    static let size = CGSize(width: 310, height: 170)

    let player: PlaybackModel
    let state: TrayPanelState
    let showAirmedy: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: TrayPanelPalette { TrayPanelPalette(theme: state.theme) }
    private var language: AppLanguage { state.language }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if state.mounted { content }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .scaleEffect(state.presented || reduceMotion ? 1 : 0.3, anchor: .top)
        .opacity(state.presented ? 1 : 0)
        .environment(\.colorScheme, palette.colorScheme)
        .environment(\.locale, Locale(identifier: language.rawValue))
    }

    @ViewBuilder private var content: some View {
        let snapshot = player.snapshot
        let track = snapshot.current
        let metadata = TrayRules.metadata(track) { language.localized($0) }

        artwork
            .offset(x: 18, y: 18)

        VStack(alignment: .leading, spacing: 2) {
            MarqueeText(text: metadata.title, font: .systemFont(ofSize: 13, weight: .semibold), color: palette.active, fade: true, pause: 5)
                .frame(height: 20)
                .accessibilityIdentifier("tray.title")
            MarqueeText(text: metadata.artist, font: .systemFont(ofSize: 12), color: palette.inactive, fade: true, pause: 5)
                .frame(height: 20)
                .accessibilityIdentifier("tray.artist")
        }
        .frame(width: 164, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: showAirmedy)
        .offset(x: 90, y: 30)

        favorite(track)
            .offset(x: 270, y: 35)

        TraySeekBar(position: snapshot.position, duration: Double(track?.duration ?? 0), trackID: track?.id ?? "",
                    palette: palette) { seconds, id in
            guard player.snapshot.current?.id == id else { return }
            player.seek(seconds, trackID: id)
        }
        .frame(width: 274, height: 20)
        .offset(x: 18, y: 86.5)

        PlaybackButtons(player: player, activeColor: palette.active, inactiveColor: palette.inactive,
                        accessibilityPrefix: "tray")
            .offset(y: 116.25)
    }

    private var artwork: some View {
        Button(action: showAirmedy) { artworkImage }
            .buttonStyle(.plain)
            .help(Text("tray.show_airmedy"))
            .accessibilityLabel(Text("tray.show_airmedy"))
            .accessibilityIdentifier("tray.artwork")
    }

    private var artworkImage: some View {
        Group {
            if let image = player.artwork {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 28))
                    .foregroundStyle(palette.artist)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 58, height: 58)
        .background(Color.primary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .contentShape(Rectangle())
    }

    private func favorite(_ track: Track?) -> some View {
        let selected = track?.isFavorite == true
        return Button {
            if let id = track?.id { player.toggleFavorite(id) }
        } label: {
            Image(systemName: selected ? "star.fill" : "star")
                .font(.system(size: 17))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? palette.active : palette.inactive)
        .opacity(track == nil ? 0.4 : 1)
        .disabled(track == nil || !player.canToggleFavorite)
        .help(Text("tray.favorite"))
        .accessibilityLabel(Text("tray.favorite"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("tray.favorite")
    }
}

/// Thumb-free seek bar between equal-width time labels. A drag previews locally and
/// seeks on release only if the same track is still current.
private struct TraySeekBar: View {
    let position: Double
    let duration: Double
    let trackID: String
    let palette: TrayPanelPalette
    let seek: (Double, String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var drag: (value: Double, trackID: String)?
    /// Released seek target, shown until playback reports it so the bar does not
    /// snap back to the stale position while the seek is in flight.
    @State private var pending: (value: Double, token: Int)?
    @State private var pendingToken = 0

    private var enabled: Bool { !trackID.isEmpty && duration > 0 }
    private var interacting: Bool { enabled && (hovering || drag != nil) }
    private var shown: Double {
        let value = drag?.value ?? pending?.value ?? position
        return value.isFinite ? max(0, min(value, max(duration, 0))) : 0
    }

    var body: some View {
        let color = interacting ? palette.title : palette.progress
        HStack(spacing: 0) {
            Text(TrayRules.time(shown))
                .frame(width: 38, alignment: .leading)
                .accessibilityIdentifier("tray.elapsed")
            bar(color: color)
            Text(TrayRules.time(enabled ? duration : 0))
                .frame(width: 38, alignment: .trailing)
                .accessibilityIdentifier("tray.duration")
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(color)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: interacting)
        .onChange(of: trackID) {
            drag = nil
            pending = nil
        }
        .onChange(of: position) {
            if let pending, abs(position - pending.value) < 1.5 { self.pending = nil }
        }
    }

    private func commit(_ value: Double) {
        pendingToken += 1
        let token = pendingToken
        pending = (value, token)
        seek(value, trackID)
        // A failed or ignored seek never reports the target; fall back to playback.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if pending?.token == token { pending = nil }
        }
    }

    private func bar(color: Color) -> some View {
        GeometryReader { geometry in
            let height: CGFloat = 6
            let fraction = duration > 0 ? shown / duration : 0
            ZStack(alignment: .leading) {
                Capsule().fill(palette.unplayed)
                Capsule().fill(color).frame(width: geometry.size.width * fraction)
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    guard enabled else { return }
                    let value = min(1, max(0, gesture.location.x / max(geometry.size.width, 1))) * duration
                    drag = (value, drag?.trackID ?? trackID)
                }
                .onEnded { _ in
                    if let drag, drag.trackID == trackID { commit(drag.value) }
                    drag = nil
                })
        }
        .accessibilityElement()
        .accessibilityLabel(Text("tray.seek"))
        .accessibilityValue(Text(verbatim: TrayRules.time(shown)))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: commit(min(duration, shown + 5))
            case .decrement: commit(max(0, shown - 5))
            @unknown default: break
            }
        }
        .accessibilityIdentifier("tray.seek")
    }
}
