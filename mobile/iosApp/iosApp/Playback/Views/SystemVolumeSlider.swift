import AVFoundation
import MediaPlayer
import SwiftUI

struct SystemVolumeSlider: View {
    @State private var control = SystemVolumeControl()
    @State private var preview: Double?

    var body: some View {
        PlayerSliderInteraction { progress, onPress in
            HStack(spacing: 12) {
                speaker("speaker.wave.1.fill", edge: .leading, progress: progress)
                slider(progress: progress, onPress: onPress)
                speaker("speaker.wave.3.fill", edge: .trailing, progress: progress)
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func slider(progress: Double, onPress: @escaping (Bool) -> Void) -> some View {
        PlayerSlider(
            value: control.value,
            upperBound: 1,
            step: 1.0 / 16,
            hitHeight: 34,
            label: "player_volume",
            preview: $preview,
            valueText: { Text($0, format: .percent.precision(.fractionLength(0))) },
            pressProgress: progress,
            onInteractionChange: onPress,
            onDrag: control.setVolume,
            onCommit: control.setVolume
        )
        // iOS applies no volume set through the hidden view on an AirPlay route, so the
        // slider is disabled there and stays frozen, even while hardware buttons change it.
        .disabled(control.isAirPlay)
        .allowsHitTesting(!control.isAirPlay)
        .opacity(control.isAirPlay ? 0.4 : 1)
        .background {
            SystemVolumeView(control: control)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func speaker(_ symbol: String, edge: HorizontalEdge, progress: Double) -> some View {
        Image(systemName: symbol)
            .font(.caption)
            .modifier(PlayerSliderFeedback(progress: progress, edge: edge))
            .accessibilityHidden(true)
    }
}

private struct SystemVolumeView: UIViewRepresentable {
    let control: SystemVolumeControl

    func makeCoordinator() -> SystemVolumeControl { control }

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        Self.blank(view)
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        Self.blank(uiView)
    }

    /// The hidden system slider only carries volume changes. Its Liquid Glass thumb draws its own
    /// highlight that ignores the view's near-zero opacity, so it gets transparent artwork instead.
    static func blank(_ view: MPVolumeView) {
        guard let slider = view.subviews.first(where: { $0 is UISlider }) as? UISlider,
              slider.currentThumbImage !== clearImage else { return }
        for state: UIControl.State in [.normal, .highlighted, .disabled, .selected] {
            slider.setThumbImage(clearImage, for: state)
            slider.setMinimumTrackImage(clearImage, for: state)
            slider.setMaximumTrackImage(clearImage, for: state)
        }
    }

    private static let clearImage = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }

    static func dismantleUIView(_ uiView: MPVolumeView, coordinator: SystemVolumeControl) {
        coordinator.detach()
    }
}

@MainActor
@Observable
private final class SystemVolumeControl {
    private(set) var value = Double(AVAudioSession.sharedInstance().outputVolume)
    private(set) var isAirPlay = false

    @ObservationIgnored private weak var volumeView: MPVolumeView?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?

    func attach(to view: MPVolumeView) {
        volumeView = view
        let session = AVAudioSession.sharedInstance()
        observation = session.observe(\.outputVolume, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.refreshVolume() }
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVolume() }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVolume() }
        }
    }

    func detach() {
        observation?.invalidate()
        observation = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        volumeView = nil
    }

    func setVolume(_ volume: Double) {
        guard !isAirPlay else { return }
        guard let volumeView,
              let slider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider else { return }
        SystemVolumeView.blank(volumeView)
        slider.setValue(Float(volume), animated: false)
        slider.sendActions(for: .valueChanged)
    }

    private func refreshVolume() {
        let session = AVAudioSession.sharedInstance()
        let airPlay = session.currentRoute.outputs.contains { $0.portType == .airPlay }
        if airPlay != isAirPlay { isAirPlay = airPlay }
        // The disabled slider stays at the volume it had before AirPlay; hardware buttons that
        // change the AirPlay volume must not move it.
        guard !airPlay else { return }
        value = Double(session.outputVolume)
    }
}
