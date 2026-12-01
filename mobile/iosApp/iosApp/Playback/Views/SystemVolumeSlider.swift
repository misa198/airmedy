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
        view.showsRouteButton = false
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}

    static func dismantleUIView(_ uiView: MPVolumeView, coordinator: SystemVolumeControl) {
        coordinator.detach()
    }
}

@MainActor
@Observable
private final class SystemVolumeControl {
    private(set) var value = Double(AVAudioSession.sharedInstance().outputVolume)

    @ObservationIgnored private weak var volumeView: MPVolumeView?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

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
    }

    func detach() {
        observation?.invalidate()
        observation = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        volumeView = nil
    }

    func setVolume(_ volume: Double) {
        guard let slider = volumeView?.subviews.first(where: { $0 is UISlider }) as? UISlider else { return }
        slider.setValue(Float(volume), animated: false)
        slider.sendActions(for: .valueChanged)
    }

    private func refreshVolume() {
        value = Double(AVAudioSession.sharedInstance().outputVolume)
    }
}
