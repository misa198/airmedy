import SwiftUI

struct PlaybackEqualizerSection: View {
    let model: PlaybackModel
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var profileName = ""
    @State private var profileEditor: ProfileEditor?
    @State private var profileToDelete: EQProfile?
    @State private var showingProfileMenu = false
    @State private var stereoWidthLive = 100.0
    @State private var stereoWidthDragging = false

    var body: some View {
        let stereoWidthFormat = FloatingPointFormatStyle<Double>.Percent().scale(1).precision(.fractionLength(0))
        SettingsSection("settings.equalizer.title", symbol: "waveform") {
            SettingsCard {
                HStack(spacing: 10) {
                    Button {
                        model.eqEnabled(!model.snapshot.eqEnabled)
                    } label: {
                        Image(systemName: "power")
                            .font(.system(size: 16))
                            .foregroundStyle(model.snapshot.eqEnabled
                                ? Color(red: 22.0 / 255, green: 163.0 / 255, blue: 74.0 / 255)
                                : palette.text)
                            .frame(width: 40, height: 40)
                            .background(palette.text.opacity(0.05), in: Circle())
                            .overlay(Circle().strokeBorder(palette.text.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("settings.equalizer.title"))
                    .accessibilityAddTraits(model.snapshot.eqEnabled ? .isSelected : [])
                    .accessibilityIdentifier("equalizer.powerButton")
                    EQProfilePicker(profiles: model.snapshot.profiles, selection: Binding(
                        get: { model.snapshot.activeEQ }, set: model.selectEQ
                    ))
                    .frame(maxWidth: .infinity)
                    Button { showingProfileMenu = true } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .foregroundStyle(palette.text.opacity(0.8))
                            .background(palette.text.opacity(0.05), in: Circle())
                            .overlay(Circle().strokeBorder(palette.text.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("settings.equalizer.title"))
                    .accessibilityIdentifier("equalizer.profileMenu")
                    .popover(isPresented: $showingProfileMenu) {
                        VStack(spacing: 2) {
                            profileMenuItem("settings.equalizer.new_profile", icon: "plus") {
                                profileName = ""
                                profileEditor = .new
                            }
                            .accessibilityIdentifier("equalizer.newProfile")
                            if let profile = model.snapshot.profiles.first(where: { $0.id == model.snapshot.activeEQ }), !profile.builtIn {
                                Divider().padding(.horizontal, 8)
                                profileMenuItem("settings.equalizer.rename_profile", icon: "pencil") {
                                    profileName = profile.name
                                    profileEditor = .rename(profile.id)
                                }
                                .accessibilityIdentifier("equalizer.renameProfile")
                                profileMenuItem("settings.equalizer.delete_profile", icon: "trash", destructive: true) {
                                    profileToDelete = profile
                                }
                                .accessibilityIdentifier("equalizer.deleteProfile")
                            }
                        }
                        .padding(6)
                        .frame(width: 200)
                        // No presentationBackground: keep the system Liquid Glass popover material.
                        .preferredColorScheme(palette.theme.colorScheme)
                        .environment(\.locale, locale)
                    }
                }
                if let profile = model.snapshot.profiles.first(where: { $0.id == model.snapshot.activeEQ }) {
                    HStack(alignment: .top, spacing: 0) {
                        EQGainSlider(label: Text("settings.equalizer.preamp"), value: model.snapshot.eqPreamp) {
                            model.eqPreamp($0)
                        }
                        ForEach(0..<10, id: \.self) { index in
                            EQGainSlider(label: Text(frequencyLabel(index)), value: profile.gains[index]) {
                                model.eqBand(profile.id, index: index, gain: $0)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(!model.snapshot.eqEnabled)
                    .opacity(model.snapshot.eqEnabled ? 1 : 0.45)
                }
                VStack(spacing: 16) {
                    HStack {
                        Text("settings.equalizer.stereo_width").fontWeight(.semibold)
                        Spacer()
                        Text(stereoWidthLive.rounded(), format: stereoWidthFormat)
                            .monospacedDigit().fontWeight(.semibold)
                    }
                    StereoWidthGauge(width: stereoWidthLive)
                        .frame(width: 160, height: 90)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    HStack(spacing: 12) {
                        Text("0").frame(width: 28, alignment: .leading)
                        Slider(value: $stereoWidthLive, in: 0...200, onEditingChanged: { editing in
                            stereoWidthDragging = editing
                            if !editing { model.stereoWidth(stereoWidthLive.rounded()) }
                        }) {
                            Text("settings.equalizer.stereo_width")
                        }
                            .labelsHidden()
                            .disabled(!model.snapshot.stereoWidthAvailable)
                            .accessibilityLabel(Text("settings.equalizer.stereo_width"))
                            .overlay {
                                GeometryReader { geometry in
                                    if stereoWidthDragging {
                                        Text(stereoWidthLive.rounded(), format: stereoWidthFormat)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.text)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(palette.surface, in: Capsule())
                                            .position(x: 10 + (geometry.size.width - 20) * CGFloat(stereoWidthLive / 200),
                                                      y: -12)
                                    }
                                }
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                        Text("200").frame(width: 28, alignment: .trailing)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                }
                .onAppear { stereoWidthLive = model.snapshot.stereoWidth }
                .onChange(of: model.snapshot.stereoWidth) { _, value in
                    if !stereoWidthDragging { stereoWidthLive = value }
                }
            }
        }
        .alert("settings.equalizer.delete_profile", isPresented: Binding(
            get: { profileToDelete != nil },
            set: { if !$0 { profileToDelete = nil } }
        ), presenting: profileToDelete) { profile in
            Button("sidebar.delete", role: .destructive) { model.deleteEQ(profile.id) }
            Button("common.cancel", role: .cancel) { }
        } message: { profile in
            Text(verbatim: profile.name)
        }
        .sheet(isPresented: Binding(
            get: { profileEditor != nil },
            set: { if !$0 { profileEditor = nil } }
        )) {
            profileEditorSheet
                .environment(\.locale, locale)
        }
    }

    private func frequencyLabel(_ index: Int) -> String {
        let frequency = Int(EQPreset.frequencies[index])
        return frequency >= 1000 ? "\(frequency / 1000)k" : "\(frequency)"
    }

    private enum ProfileEditor: Equatable {
        case new
        case rename(String)
    }

    private func profileMenuItem(_ title: LocalizedStringKey, icon: String, destructive: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        Button {
            showingProfileMenu = false
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 16)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 14))
            .foregroundStyle(destructive ? Color.red : palette.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var profileEditorSheet: some View {
        AppDialog(title: profileEditorTitle,
                  confirmLabel: profileEditor == .new ? "settings.equalizer.add_profile" : "settings.equalizer.rename_profile",
                  isConfirmDisabled: profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  onCancel: { profileEditor = nil },
                  onConfirm: {
            let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
            switch profileEditor {
            case .new: model.createEQ(name)
            case .rename(let id): model.renameEQ(id, name: name)
            case nil: break
            }
            profileEditor = nil
        }) {
            AppTextField(label: "settings.equalizer.profile_name_placeholder", text: $profileName, showsLabel: false,
                         clearable: false, fieldIdentifier: "equalizer.profileName", autoFocus: true)
        }
    }

    private var profileEditorTitle: LocalizedStringKey {
        profileEditor == .new ? "settings.equalizer.new_profile" : "settings.equalizer.rename_profile"
    }
}

private struct EQProfilePicker: View {
    @Environment(\.locale) private var locale
    let profiles: [EQProfile]
    @Binding var selection: String

    var body: some View {
        LiquidGlassSelect("settings.equalizer.select_profile", selection: $selection,
                          options: profiles.map(\.id), identifier: "equalizer.profilePicker") { id, _ in
            profiles.first(where: { $0.id == id }).map(title(for:)) ?? id
        }
    }

    private func title(for profile: EQProfile) -> String {
        guard profile.builtIn else { return profile.name }
        let key = String.LocalizationValue("settings.equalizer.presets." + profile.id)
        return String(localized: LocalizedStringResource(key, locale: locale))
    }
}

private struct EQGainSlider: View {
    let label: Text
    let value: Double
    let onChange: (Double) -> Void
    @Environment(\.themePalette) private var palette
    @State private var dragValue: Double
    @State private var editing = false

    init(label: Text, value: Double, onChange: @escaping (Double) -> Void) {
        self.label = label
        self.value = value
        self.onChange = onChange
        _dragValue = State(initialValue: value)
    }

    var body: some View {
        VStack(spacing: 10) {
            Text(dragValue, format: .number.precision(.fractionLength(1)).sign(strategy: .always()))
                .font(.system(size: 10)).monospacedDigit().foregroundStyle(palette.muted)
            NativeEQSlider(value: $dragValue, editing: $editing, onChange: onChange)
                .frame(width: 44, height: 190)
                .accessibilityLabel(label)
            label.font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .onChange(of: value) { _, newValue in
            if !editing { dragValue = newValue }
        }
    }

}

private struct NativeEQSlider: NSViewRepresentable {
    @Binding var value: Double
    @Binding var editing: Bool
    let onChange: (Double) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.themePalette) private var palette
    @Environment(AppearanceState.self) private var appearance

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TrackingSlider {
        let slider = TrackingSlider()
        slider.minValue = -12
        slider.maxValue = 12
        slider.isVertical = true
        slider.numberOfTickMarks = 1
        slider.tintProminence = .primary
        slider.isContinuous = true
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.onEditingChanged = { editing = $0 }
        return slider
    }

    func updateNSView(_ slider: TrackingSlider, context: Context) {
        context.coordinator.parent = self
        slider.isEnabled = isEnabled
        slider.appearance = NSAppearance(named: palette.theme == .light ? .aqua : .darkAqua)
        slider.trackFillColor = NSColor(appearance.primary.color)
        if !slider.isTracking { slider.doubleValue = value }
    }

    final class Coordinator: NSObject {
        var parent: NativeEQSlider
        init(_ parent: NativeEQSlider) { self.parent = parent }

        @objc func changed(_ slider: NSSlider) {
            let gain = min(12, max(-12, (slider.doubleValue * 2).rounded() / 2))
            slider.doubleValue = gain
            guard gain != parent.value else { return }
            parent.value = gain
            parent.onChange(gain)
        }
    }
}

private final class TrackingSlider: NSSlider {
    var isTracking = false
    var onEditingChanged: ((Bool) -> Void)?

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        onEditingChanged?(true)
        super.mouseDown(with: event)
        isTracking = false
        onEditingChanged?(false)
    }
}

private struct StereoWidthGauge: View {
    let width: Double
    @Environment(\.themePalette) private var palette

    var body: some View {
        let center = CGPoint(x: 80, y: 80)
        let radius = 60.0
        let angle = width / 200 * .pi / 2
        let left = CGPoint(x: center.x - radius * sin(angle), y: center.y - radius * cos(angle))
        let sector = Path { path in
            path.move(to: center)
            path.addLine(to: left)
            if angle > 0 {
                path.addArc(center: center, radius: radius,
                            startAngle: .radians(-.pi / 2 - angle), endAngle: .radians(-.pi / 2 + angle),
                            clockwise: false)
                path.closeSubpath()
            }
        }
        return ZStack {
            Path { path in
                path.addArc(center: center, radius: radius,
                            startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            }
            .stroke(palette.text.opacity(0.1), lineWidth: 1.5)

            Path { path in
                path.move(to: center)
                path.addLine(to: CGPoint(x: 80, y: 20))
            }
            .stroke(palette.text.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

            Path { path in
                path.move(to: center)
                path.addLine(to: CGPoint(x: 37.6, y: 37.6))
                path.move(to: center)
                path.addLine(to: CGPoint(x: 122.4, y: 37.6))
            }
            .stroke(palette.text.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

            sector.fill(Color.accentColor.opacity(0.12))
            sector.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                .position(center)
            Text("settings.equalizer.mono").position(x: 80, y: 10)
            Text("L").position(x: 29, y: 25)
            Text("R").position(x: 131, y: 25)
            Text("settings.equalizer.wide").position(x: 15, y: 84)
            Text("settings.equalizer.wide").position(x: 145, y: 84)
        }
        .frame(width: 160, height: 90)
        .font(.system(size: 9))
        .foregroundStyle(palette.muted)
    }
}
