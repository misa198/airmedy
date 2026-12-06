import AVKit
import OSLog
import SwiftUI
import UIKit

struct PlayerAirPlayOutput: Equatable {
    let name: String?

    init?(portType: AVAudioSession.Port, portName: String) {
        guard portType == .airPlay else { return nil }
        let name = portName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.isEmpty || name.caseInsensitiveCompare("AirPlay") == .orderedSame ? nil : name
    }

    var symbol: String? {
        guard let name else { return nil }
        // shortcut: AirPlay exposes the route name but no device model, use model metadata if it becomes available.
        if name.localizedCaseInsensitiveContains("Mac mini") { return "macmini" }
        if name.localizedCaseInsensitiveContains("Mac Studio") { return "macstudio" }
        if name.localizedCaseInsensitiveContains("MacBook") { return "laptopcomputer" }
        if name.localizedCaseInsensitiveContains("iMac") { return "desktopcomputer" }
        if name.localizedCaseInsensitiveContains("Apple TV") { return "appletv" }
        if name.localizedCaseInsensitiveContains("HomePod mini") { return "homepodmini" }
        if name.localizedCaseInsensitiveContains("HomePod") { return "homepod" }
        return nil
    }
}

enum FullScreenPlayerPanel {
    case lyrics, queue

    func toggled(from selection: Self?) -> Self? {
        selection == self ? nil : self
    }

    var title: LocalizedStringResource {
        switch self {
        case .lyrics: "player_lyrics"
        case .queue: "player_queue"
        }
    }

    var symbol: String {
        switch self {
        case .lyrics: "quote.bubble"
        case .queue: "list.bullet"
        }
    }
}

enum FullScreenPlayerSwipe: Equatable {
    case dismiss, previous, next

    enum Axis {
        case vertical, horizontal

        init?(translation: CGSize) {
            let width = abs(translation.width)
            let height = abs(translation.height)
            if height > width * 1.25 {
                self = .vertical
            } else if width > 0, width >= height * 1.25 {
                self = .horizontal
            } else {
                return nil
            }
        }

        func verticalOffset(for translation: CGSize) -> CGFloat {
            self == .vertical ? max(0, translation.height) : 0
        }

        func horizontalOffset(for translation: CGSize) -> CGFloat {
            self == .horizontal ? min(max(translation.width, -64), 64) : 0
        }
    }

    static func action(
        axis: Axis?, translation: CGSize, predictedEnd: CGSize, horizontalVelocity: CGFloat,
        playerHeight: CGFloat, startsInMediaArea: Bool
    ) -> Self? {
        if axis == .vertical, translation.height > 0,
           translation.height > playerHeight * 0.25 || predictedEnd.height > playerHeight * 0.6 {
            return .dismiss
        }

        let distance = abs(translation.width)
        guard startsInMediaArea, axis == .horizontal,
              distance >= 52 || (distance >= 28 && abs(horizontalVelocity) >= 1_200) else { return nil }
        return translation.width < 0 ? .next : .previous
    }
}

extension EnvironmentValues {
    /// The fullscreen player's height, which bounds every panel height. Lyrics and Queue lay out
    /// at this height and reveal only the panel's part, so the controls collapsing never resizes them.
    @Entry var playerPanelStableHeight: CGFloat = 0
}

struct FullScreenPlayerMetadataReturn {
    static let duration = 0.30

    let origin: CGFloat
    let start: Date

    func offset(at date: Date) -> CGFloat {
        let remaining = 1 - min(max(date.timeIntervalSince(start) / Self.duration, 0), 1)
        return origin * CGFloat(remaining * remaining * remaining)
    }
}

/// The fullscreen player owns the panel selection for each presentation.
struct FullScreenPlayerView: View {
    private struct PendingTrackSwipe {
        let id = UUID()
        let trackID: String
        let command: Task<String?, Never>
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(PlaybackPreferences.self) private var preferences: PlaybackPreferences?
    @Environment(PlayerLyricsModel.self) private var lyrics: PlayerLyricsModel?
    @Environment(SyncModel.self) private var syncModel: SyncModel?
    @Environment(AppRouter.self) private var router: AppRouter?
    @State private var panel: FullScreenPlayerPanel?
    @State private var lyricsSelection = LyricsAuxiliarySelection()
    @State private var controlsAutoHide = LyricsControlsAutoHide()
    @GestureState private var controlsPressed = false
    @State private var trackMenu = LibraryTrackMenuState()
    @State private var trackContext: (track: LibraryDetailTrack, isFavorite: Bool)?
    @State private var favoriteBounce = 0
    @State private var queueBadgeVisible = true
    @State private var expandedMetadataHeight: CGFloat = 54
    @State private var mediaFrame = CGRect.null
    @GestureState private var isDragging = false
    @State private var dragAxis: FullScreenPlayerSwipe.Axis?
    @State private var trackDragOffset: CGFloat = 0
    @State private var pendingTrackSwipe: PendingTrackSwipe?
    @State private var metadataReturn: FullScreenPlayerMetadataReturn?
    @State private var resolvedArtworkURL: URL?
    @State private var hasEntered = false
    @State private var isQueueReordering = false
    @State private var airPlayOutput: PlayerAirPlayOutput?
    @State private var dragOffset: CGFloat = 0
    /// Identifies this presentation's lyrics request among other idle timer holds.
    @State private var idleTimerHold = UUID()

    private static let metadataButtonDiameter: CGFloat = 32
    private static let metadataButtonContentWidth: CGFloat = 36
    private static let metadataButtonHitSize: CGFloat = 44
    private static let metadataButtonTrailingInset =
        (metadataButtonHitSize + metadataButtonContentWidth) / 2 - metadataButtonDiameter
    private static let panelButtonSelectionDuration = 0.22
    private static let controlsCollapseDuration = 0.32

    private struct AutoHideKey: Equatable {
        let enabled: Bool
        let paused: Bool
        let pressed: Bool
        let collapsed: Bool
    }

    var body: some View {
        let trackID = playback?.item?.trackID
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let height = proxy.size.height + insets.top + insets.bottom
            let artworkReady = resolvedArtworkURL == playback?.item?.artworkURL
            let drag = playerDrag(height: height, contentOrigin: proxy.frame(in: .global).origin)
            content(size: proxy.size, drag: drag)
                .environment(\.playerPanelStableHeight, height)
                .coordinateSpace(.named("fullScreenPlayerContent"))
                .contentShape(.rect)
                .background {
                    // Keep the backdrop's full bounds as the player moves away from the safe area edges.
                    FullScreenPlayerBackdrop(
                        artworkURL: playback?.item?.artworkURL,
                        livingStyle: preferences?.livingArtworkBackground == false ? nil : preferences?.livingArtworkStyle ?? .mesh
                    )
                        .padding(EdgeInsets(top: -insets.top, leading: -insets.leading,
                                            bottom: -insets.bottom, trailing: -insets.trailing))
                }
                .environment(\.colorScheme, .dark)
                .offset(y: hasEntered || reduceMotion ? 0 : height)
                .offset(y: dragOffset)
                .gesture(drag, including: panel != nil ? .subviews : .all)
                .onChange(of: isDragging) { _, dragging in
                    guard !dragging, dragAxis != nil else { return }
                    resetDrag(verticalVelocity: 0)
                    if pendingTrackSwipe == nil { returnMetadata() }
                }
                .onChange(of: proxy.size.height > 0 && artworkReady, initial: true) { _, ready in
                    guard ready, !hasEntered else { return }
                    // Start with the same cover image for every frame of the entrance.
                    withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.52)) {
                        hasEntered = true
                    }
                }
        }
        // Clear so the app shows above the player while it is dragged down.
        .presentationBackground(.clear)
        .onChange(of: Self.shouldKeepScreenOnForLyrics(
            enabled: preferences?.keepScreenOnForLyrics == true,
            panel: panel,
            isPlaying: playback?.isPlaying == true,
            isSceneActive: scenePhase == .active,
            isFindingLyrics: trackMenu.sheet != nil
        ), initial: true) { _, keepScreenOn in
            IdleTimerHolds.shared.set(keepScreenOn, for: idleTimerHold)
        }
        .onDisappear {
            IdleTimerHolds.shared.set(false, for: idleTimerHold)
        }
        .onChange(of: playback?.item?.trackID) { _, trackID in
            if let pendingTrackSwipe, trackID != pendingTrackSwipe.trackID { returnMetadata() }
        }
        .task(id: pendingTrackSwipe?.id) { [pending = pendingTrackSwipe] in
            guard let pending else { return }
            let trackID = await pending.command.value
            guard !Task.isCancelled, pendingTrackSwipe?.id == pending.id else { return }
            // Previous can restart this track, and Next can stop at the queue boundary.
            if trackID == pending.trackID { returnMetadata() }
        }
        .task(id: metadataReturn?.start) { [start = metadataReturn?.start] in
            guard let start else { return }
            try? await Task.sleep(for: .seconds(FullScreenPlayerMetadataReturn.duration))
            guard !Task.isCancelled, metadataReturn?.start == start else { return }
            metadataReturn = nil
        }
        .task(id: panel == .queue) { [queueSelected = panel == .queue] in
            guard !queueSelected, !queueBadgeVisible else { return }
            if !reduceMotion {
                // Give the selected background one frame to clear after the fade.
                try? await Task.sleep(for: .seconds(Self.panelButtonSelectionDuration + 0.016))
            }
            guard !Task.isCancelled, panel != .queue else { return }
            queueBadgeVisible = true
        }
        .accessibilityIdentifier("fullScreenPlayer")
        .accessibilityAction(.escape) { dismiss() }
        .modifier(LibraryTrackMenuPresentation(menu: $trackMenu))
        .task(id: PlayerTrackContextRequest(trackID: trackID, libraryRevision: syncModel?.libraryRevision,
                                            playlistRevision: syncModel?.playlistRevision)) {
            guard let trackID, let syncModel else {
                trackContext = nil
                return
            }
            do {
                let context = try await syncModel.trackMenuContext(trackID: trackID)
                try Task.checkCancellation()
                guard playback?.item?.trackID == trackID else { return }
                trackContext = context
            } catch {
                guard !Task.isCancelled else { return }
                trackContext = nil
                Log.sync.error("Unable to load player track menu: \(String(describing: error))")
            }
        }
    }

    static func lyricsAreVisible(panel: FullScreenPlayerPanel?, scenePhase: ScenePhase) -> Bool {
        // A partially revealed Control Center can leave the lyrics visible in an inactive scene.
        panel == .lyrics && scenePhase != .background
    }

    static func shouldKeepScreenOnForLyrics(enabled: Bool, panel: FullScreenPlayerPanel?, isPlaying: Bool,
                                           isSceneActive: Bool, isFindingLyrics: Bool) -> Bool {
        enabled && panel == .lyrics && isPlaying && isSceneActive && !isFindingLyrics
    }

    // A single recognizer lets a drag beginning on the artwork go in either direction.
    private func playerDrag(height: CGFloat, contentOrigin: CGPoint) -> some Gesture {
        func startsInMediaArea(_ start: CGPoint) -> Bool {
            mediaFrame.contains(CGPoint(x: start.x - contentOrigin.x, y: start.y - contentOrigin.y))
        }

        return DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                let translation = value.translation
                dragAxis = dragAxis ?? FullScreenPlayerSwipe.Axis(translation: translation)
                dragOffset = dragAxis?.verticalOffset(for: translation) ?? 0
                if !reduceMotion, playback?.hasItem == true, dragAxis == .horizontal,
                   startsInMediaArea(value.startLocation) {
                    pendingTrackSwipe = nil
                    metadataReturn = nil
                    trackDragOffset = dragAxis?.horizontalOffset(for: translation) ?? 0
                }
            }
            .onEnded { value in
                let action = FullScreenPlayerSwipe.action(
                    axis: dragAxis, translation: value.translation, predictedEnd: value.predictedEndTranslation,
                    horizontalVelocity: value.velocity.width, playerHeight: height,
                    startsInMediaArea: startsInMediaArea(value.startLocation)
                )
                if action == .dismiss {
                    dragAxis = nil
                    let velocity = value.velocity.height / max(height - dragOffset, 1)
                    withAnimation(.interpolatingSpring(duration: 0.3, bounce: 0,
                                                       initialVelocity: min(max(velocity, 0), 12))) {
                        dragOffset = height
                    } completion: {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { dismiss() }
                    }
                    return
                }

                resetDrag(verticalVelocity: value.velocity.height)
                if let action, let playback, let trackID = playback.item?.trackID {
                    UISelectionFeedbackGenerator().selectionChanged()
                    let command = action == .next ? playback.next() : playback.previous()
                    if trackDragOffset != 0 {
                        pendingTrackSwipe = PendingTrackSwipe(trackID: trackID, command: command)
                    }
                } else if pendingTrackSwipe == nil {
                    returnMetadata()
                }
            }
    }

    private func resetDrag(verticalVelocity: CGFloat) {
        dragAxis = nil
        guard dragOffset > 0 else { return }
        let velocity = -verticalVelocity / dragOffset
        withAnimation(.interpolatingSpring(duration: 0.35, bounce: 0.2,
                                           initialVelocity: min(max(velocity, 0), 12))) {
            dragOffset = 0
        }
    }

    private func returnMetadata() {
        pendingTrackSwipe = nil
        guard trackDragOffset != 0 else { return }
        metadataReturn = FullScreenPlayerMetadataReturn(origin: trackDragOffset, start: .now)
        trackDragOffset = 0
    }

    private func content(size: CGSize, drag: some Gesture) -> some View {
        let short = size.height < 640
        let wide = short && size.width > size.height
        let maxWidth: CGFloat = wide ? 960 : 560
        let queueInset = 16 + max(size.width - maxWidth, 0) / 2
        let queueInsets = EdgeInsets(top: 0, leading: queueInset, bottom: 0, trailing: wide ? 16 : queueInset)
        let layout = wide ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 0))
        // Open panels scroll vertically, so only the header and grabber dismiss the player.
        let headerDrag: GestureMask = panel != nil && !isQueueReordering ? .all : .subviews
        // Phone Lyrics tucks the controls away after a quiet period; any other state shows them.
        // An inactive scene (Control Center, Notification Center) only pauses the timer: it keeps
        // collapsed controls collapsed instead of revealing them without a touch.
        let autoHideEnabled = !wide && hasEntered && panel == .lyrics && !isQueueReordering
            && !voiceOverEnabled
        let autoHidePaused = scenePhase != .active
        let controlsCollapsed = autoHideEnabled && controlsAutoHide.collapsed
        let controlsHidden = isQueueReordering || controlsCollapsed
        let collapseAnimation: Animation? = reduceMotion
            ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: Self.controlsCollapseDuration)

        return VStack(spacing: 0) {
            grabber
                .contentShape(.rect)
                .gesture(drag, including: headerDrag)
            layout {
                mediaArea(short: short, drag: drag, headerDrag: headerDrag, queueInsets: queueInsets,
                          controlsCollapsed: controlsCollapsed) {
                    controlsAutoHide.reveal(animation: collapseAnimation)
                }
                VStack(spacing: short ? 6 : 18) {
                    PlayerProgressBar()
                        // The quality alert uses the app's appearance to resolve its action tint.
                        .environment(\.colorScheme, colorScheme)
                        .id(playback?.item?.trackID)
                    transport(short: short)
                    SystemVolumeSlider()
                    secondaryActions
                }
                .frame(width: wide ? size.width * 0.4 : nil)
                // Observe, without consuming, touches on the controls to hold the idle timer.
                .simultaneousGesture(DragGesture(minimumDistance: 0).updating($controlsPressed) { _, pressed, _ in
                    pressed = true
                })
                .padding(.top, wide ? 0 : short ? 6 : 12)
                .fixedSize(horizontal: false, vertical: true)
                .geometryGroup()
                .offset(y: wide && isQueueReordering && !reduceMotion ? size.height : 0)
                .frame(height: !wide && controlsHidden ? 0 : nil, alignment: .topLeading)
                .opacity(controlsHidden ? 0 : 1)
                .allowsHitTesting(!controlsHidden)
                .accessibilityHidden(controlsHidden)
                .disabled(playback?.hasItem != true)
            }
        }
        .task(id: AutoHideKey(enabled: autoHideEnabled, paused: autoHidePaused, pressed: controlsPressed,
                              collapsed: controlsAutoHide.collapsed)) {
            await controlsAutoHide.run(enabled: autoHideEnabled, paused: autoHidePaused, pressed: controlsPressed,
                                       animation: collapseAnimation)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, short ? 0 : 12)
        .frame(maxWidth: maxWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
    }

    private func mediaArea(short: Bool, drag: some Gesture, headerDrag: GestureMask, queueInsets: EdgeInsets,
                           controlsCollapsed: Bool, onShowControls: @escaping () -> Void) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let compact = panel != nil
            let compactSize: CGFloat = short ? 60 : 72
            let status = playback?.snapshot.status ?? .idle
            let cover = Self.artworkFrame(in: size, metadataHeight: expandedMetadataHeight,
                                          compactSize: compactSize, compact: compact, status: status)
            let coverX = layoutDirection == .leftToRight ? cover.minX : -cover.minX

            ZStack(alignment: .topLeading) {
                if let panel {
                    panelContent(panel, queueInsets: queueInsets, controlsCollapsed: controlsCollapsed,
                                 onShowControls: onShowControls)
                        .frame(height: max(size.height - compactSize - 8, 0), alignment: .top)
                        .clipped()
                        .padding(.leading, panel == .queue ? -queueInsets.leading : 0)
                        .padding(.trailing, panel == .queue ? -queueInsets.trailing : 0)
                        .padding(.top, compactSize + 8)
                        .transition(.opacity)
                }
                Color.clear.overlay(alignment: .topLeading) {
                    Button { selectPanel(nil) } label: {
                        artwork(compact: compact)
                            .frame(width: cover.width, height: cover.height)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(compact)
                    .accessibilityHidden(!compact)
                    .accessibilityLabel(Text("close"))
                    .accessibilityIdentifier("fullScreenPlayer.compactArtwork")
                    .geometryGroup()
                    .simultaneousGesture(drag, including: headerDrag)
                    .offset(x: coverX, y: cover.minY)
                    .animation(reduceMotion || compact ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.5),
                               value: status.isPaused)
                }

                if compact {
                    metadata(compact: true)
                        .frame(height: compactSize)
                        .contentShape(.rect)
                        .simultaneousGesture(drag, including: headerDrag)
                        .padding(.leading, compactSize + 14)
                        .transition(metadataTransition(offset: 12, entranceDuration: 0.20))
                        .zIndex(1)
                } else {
                    metadata(compact: false)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if panel == nil { expandedMetadataHeight = height }
                        }
                        .frame(maxHeight: .infinity, alignment: .bottomLeading)
                        .transition(metadataTransition(offset: -10, entranceDuration: 0.16))
                        .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("fullScreenPlayerContent"))
        } action: { frame in
            mediaFrame = frame
        }
    }

    static func artworkFrame(
        in size: CGSize, metadataHeight: CGFloat, compactSize: CGFloat, compact: Bool, status: PlaybackSnapshot.Status
    ) -> CGRect {
        if compact { return CGRect(x: 0, y: 0, width: compactSize, height: compactSize) }
        let artworkArea = max(size.height - metadataHeight - 16, 0)
        let side = min(size.width, artworkArea) * (status.isPaused ? 0.75 : 1)
        return CGRect(x: (size.width - side) / 2, y: (artworkArea - side) / 2, width: side, height: side)
    }

    private func selectPanel(_ selection: FullScreenPlayerPanel?) {
        // Match the Android phone player's artwork size and position tween.
        withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.32)) {
            panel = selection?.toggled(from: panel)
            if panel == .queue { queueBadgeVisible = false }
            isQueueReordering = false
        }
    }

    private func metadataTransition(offset: CGFloat, entranceDuration: Double) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let exitDuration = 0.12
        let motion = AnyTransition.offset(y: offset).combined(with: .opacity)
        return .asymmetric(
            insertion: motion.animation(.easeInOut(duration: entranceDuration).delay(exitDuration)),
            removal: motion.animation(.easeInOut(duration: exitDuration))
        )
    }

    // MARK: Sections

    private var grabber: some View {
        Capsule()
            .fill(.white.opacity(0.4))
            .frame(width: 52, height: 4)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .accessibilityHidden(true)
    }

    private func artwork(compact: Bool) -> some View {
        FullScreenPlayerArtwork(url: playback?.item?.artworkURL, compact: compact,
                                blendArtwork: preferences?.blendArtworkDuringCrossfade ?? true,
                                isEntering: !hasEntered,
                                transition: playback?.snapshot.artworkTransition) { url in
            if !hasEntered { resolvedArtworkURL = url }
        }
    }

    private func metadata(compact: Bool) -> some View {
        let item = playback?.item
        let context = trackContext.flatMap { $0.track.id == item?.trackID ? $0 : nil }
        return HStack(alignment: .center, spacing: 4) {
            TimelineView(.animation(paused: metadataReturn == nil || reduceMotion)) { context in
                let offset = metadataReturn?.offset(at: context.date) ?? trackDragOffset
                ZStack(alignment: .leading) {
                    metadataText(item: item, compact: compact)
                        .id(item?.trackID)
                        .transition(.identity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .offset(x: reduceMotion ? 0 : offset)
                .clipped()
            }

            HStack(spacing: 0) {
                if !compact {
                    favoriteButton(context)
                        .transition(.opacity)
                }
                overflowMenu(context, alignment: compact ? .center : .leading)
            }
        }
        // Align the visible overflow icon, including its touch-target inset, to the trailing edge.
        .padding(.trailing, compact ? 0 : -Self.metadataButtonTrailingInset)
    }

    private func metadataText(item: PlaybackItem?, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let item {
                PlayerMarqueeText(text: item.title)
                    .id(item.title)
                    .font((compact ? Font.headline : .title2).weight(.bold))
                if case .failed(let message) = playback?.snapshot.status {
                    Text(verbatim: message)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                } else {
                    PlayerMarqueeText(text: item.artist)
                        .id(item.artist)
                        .font(compact ? .subheadline : .body)
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else {
                Text("mini_player_not_playing")
                    .font(.title3.weight(.semibold))
            }
        }
        .lineLimit(1)
    }

    private func transport(short: Bool) -> some View {
        let height: CGFloat = short ? 50 : 64
        let isPlaying = playback?.isPlaying == true
        return HStack(spacing: 20) {
            PlayerTransportButton(control: .previous, iconSize: 30) { playback?.previous() }
                .frame(minWidth: TransportTapStyle.hitSize, maxWidth: 64)
                .accessibilityIdentifier("fullScreenPlayer.previous")
            PlayerTransportButton(control: .playPause, iconSize: 44, isPlaying: isPlaying) {
                playback?.togglePlayPause()
            }
            .frame(minWidth: TransportTapStyle.hitSize, maxWidth: 64)
            .accessibilityIdentifier("fullScreenPlayer.playPause")
            PlayerTransportButton(control: .next, iconSize: 30) { playback?.next() }
                .frame(minWidth: TransportTapStyle.hitSize, maxWidth: 64)
                .accessibilityIdentifier("fullScreenPlayer.next")
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    private var secondaryActions: some View {
        let outputSymbol = airPlayOutput?.symbol
        return HStack(spacing: 0) {
            panelButton(.lyrics)
            RoutePickerButton(isAirPlayActive: airPlayOutput != nil)
                .frame(width: 44, height: 44)
                .scaleEffect(1.1)
                // Keep the native picker tappable while the app draws the active icon.
                .opacity(outputSymbol == nil ? 1 : 0.02)
                .overlay {
                    if let outputSymbol {
                        Image(systemName: outputSymbol)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(AirmedyColors.primaryColor)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(Text("player_cast"))
                .frame(maxWidth: .infinity)
            panelButton(.queue)
        }
        .overlay(alignment: .bottom) {
            if let outputName = airPlayOutput?.name {
                HStack(spacing: 4) {
                    Text(verbatim: UIDevice.current.localizedModel)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "arrow.forward")
                        .accessibilityHidden(true)
                    Text(verbatim: outputName)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
                .alignmentGuide(.bottom) { $0[.top] + 8 }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("fullScreenPlayer.airPlayOutput")
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { refreshAirPlayOutput() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)) { _ in
            refreshAirPlayOutput()
        }
    }

    private func refreshAirPlayOutput() {
        airPlayOutput = AVAudioSession.sharedInstance().currentRoute.outputs
            .compactMap { PlayerAirPlayOutput(portType: $0.portType, portName: $0.portName) }
            .first
    }

    private func panelButton(_ target: FullScreenPlayerPanel) -> some View {
        let selected = panel == target
        let queue = playback?.snapshot.queue ?? PlaybackSnapshot.Queue()
        return Button { selectPanel(target) } label: {
            Image(systemName: target.symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(selected ? Color.black.opacity(0.7) : .white.opacity(0.6))
                .frame(width: 48, height: 48)
                .background(Color.white.opacity(selected ? 0.8 : 0), in: .circle)
                .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: Self.panelButtonSelectionDuration), value: selected)
                .contentShape(.rect)
                .overlay(alignment: .topTrailing) {
                    if target == .queue, !selected, queueBadgeVisible || reduceMotion,
                       let symbol = Self.queueStatusBadgeSymbol(for: queue) {
                        Image(systemName: symbol)
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 15, height: 15)
                            .background(.white.opacity(0.12), in: .circle)
                            .offset(x: layoutDirection == .leftToRight ? 3 : -3, y: -3)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .transition(.identity)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(target.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(target == .lyrics ? "fullScreenPlayer.lyrics" : "fullScreenPlayer.queue")
        .frame(maxWidth: .infinity)
    }

    static func queueStatusBadgeSymbol(for queue: PlaybackSnapshot.Queue) -> String? {
        if queue.shuffle { return "shuffle" }
        switch queue.repeatMode {
        case .off: return nil
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private func panelContent(_ panel: FullScreenPlayerPanel, queueInsets: EdgeInsets, controlsCollapsed: Bool,
                              onShowControls: @escaping () -> Void) -> some View {
        let queue = playback?.snapshot.queue ?? PlaybackSnapshot.Queue()
        return VStack(alignment: .leading, spacing: 8) {
            // Lyrics has no header; its language picker floats in the panel's bottom corner.
            if panel == .queue {
                HStack(spacing: 8) {
                    Text(panel.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if playback?.snapshot.moodRadioActive == true {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .accessibilityLabel(Text("player_mood_radio_active"))
                    }
                    Spacer()
                    toggleButton("shuffle", active: queue.shuffle, label: "player_shuffle") { playback?.toggleShuffle() }
                        .accessibilityIdentifier("fullScreenPlayer.shuffle")
                    toggleButton(queue.repeatMode == .one ? "repeat.1" : "repeat", active: queue.repeatMode != .off,
                                 label: repeatLabel(queue.repeatMode)) { playback?.cycleRepeatMode() }
                        .accessibilityIdentifier("fullScreenPlayer.repeat")
                }
                .padding(.leading, queueInsets.leading)
                .padding(.trailing, queueInsets.trailing)
            }
            if panel == .lyrics, let playback, let lyrics {
                PlayerLyricsPanel(lyrics: lyrics, playback: playback, selection: $lyricsSelection,
                                  isVisible: Self.lyricsAreVisible(panel: self.panel, scenePhase: scenePhase),
                                  showsControlsButton: controlsCollapsed, onShowControls: onShowControls)
            }
            if panel == .queue, let playback {
                PlayerQueuePanel(playback: playback, queue: queue, entries: playback.queueEntries,
                                 loadedEntryIDs: playback.queueEntriesLoadedIDs,
                                 isPlaying: playback.isPlaying, rowInsets: queueInsets,
                                 menu: $trackMenu, onNavigate: openLibraryDestination, onReorderDragChanged: { dragging in
                    guard panel == self.panel else { return }
                    withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.28)) {
                        isQueueReordering = dragging
                    }
                }, isReordering: isQueueReordering)
                    .environment(\.colorScheme, colorScheme)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier(panel == .lyrics ? "fullScreenPlayer.lyricsPanel" : "fullScreenPlayer.queuePanel")
    }

    private func repeatLabel(_ mode: PlayerRepeatMode) -> LocalizedStringResource {
        switch mode {
        case .off: "player_repeat_off"
        case .all: "player_repeat_all"
        case .one: "player_repeat_one"
        }
    }

    // MARK: Building blocks

    private func toggleButton(_ symbol: String, active: Bool, label: LocalizedStringResource,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(active ? Color.black.opacity(0.7) : .white)
                .frame(width: 64, height: 36)
                .background(.white.opacity(active ? 0.8 : 0.1), in: .capsule)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: active)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func overflowMenu(_ context: (track: LibraryDetailTrack, isFavorite: Bool)?,
                              alignment: Alignment) -> some View {
        // A native menu builds its items once on open; a SwiftUI Menu here would rebuild on every
        // playback progress update, making its text flicker and its actions drop taps.
        // The native button draws the circle itself so the menu transition hides it, as on system buttons.
        let contentInset = (Self.metadataButtonHitSize - Self.metadataButtonContentWidth) / 2
        let alignmentInset = alignment == .leading ? 0 : (Self.metadataButtonContentWidth - Self.metadataButtonDiameter) / 2
        return LibraryMenuButton(accessibilityLabel: String(localized: "player_more", locale: locale),
                                 accessibilityIdentifier: "fullScreenPlayer.more",
                                 glyph: .init(symbol: "ellipsis", diameter: Self.metadataButtonDiameter,
                                              leadingInset: contentInset + alignmentInset)) {
            guard let context else { return [] }
            return LibraryTrackMenuItems.make(
                track: context.track, playback: playback, syncModel: syncModel, hasLyrics: lyrics != nil,
                isFavorite: context.isFavorite, locale: locale, menu: $trackMenu, showsQueueActions: false,
                lyricsDuration: (playback?.snapshot.duration).flatMap { $0 > 0 ? $0 : nil },
                onNavigate: router == nil ? nil : openLibraryDestination
            )
        }
        .frame(width: Self.metadataButtonHitSize, height: Self.metadataButtonHitSize)
        .disabled(context == nil)
    }

    private func openLibraryDestination(_ destination: LibraryTrackDestination) {
        guard let router else { return }
        if router.selectedTab != .library { router.select(.library) }
        router.push(destination, in: .library)
        dismiss()
    }

    private func circleButtonLabel(_ symbol: String, alignment: Alignment) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: Self.metadataButtonDiameter, height: Self.metadataButtonDiameter)
            .background(.white.opacity(0.15), in: .circle)
            .frame(width: Self.metadataButtonContentWidth, alignment: alignment)
            .frame(width: Self.metadataButtonHitSize, height: Self.metadataButtonHitSize)
            .contentShape(.rect)
    }

    private func favoriteButton(_ context: (track: LibraryDetailTrack, isFavorite: Bool)?) -> some View {
        let isFavorite = context?.isFavorite == true
        return Button {
            guard let context, let syncModel else { return }
            LibraryTrackMenuState.updateMembership(syncModel, trackID: context.track.id,
                                                   playlistID: LibraryPlaylist.favoritesID,
                                                   isMember: !isFavorite, menu: $trackMenu) {
                guard !isFavorite, playback?.item?.trackID == context.track.id,
                      trackContext?.track.id == context.track.id else { return }
                trackContext?.isFavorite = true
                favoriteBounce += 1
            }
        } label: {
            let bounceCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.4, y: 0),
                                               endControlPoint: UnitPoint(x: 0.2, y: 1))
            let bounces = isFavorite && !reduceMotion
            circleButtonLabel(isFavorite ? "star.fill" : "star", alignment: .trailing)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: favoriteBounce) { label, scale in
                    label.scaleEffect(bounces ? scale : 1)
                } keyframes: { _ in
                    MoveKeyframe(1)
                    LinearKeyframe(1.14, duration: 0.12, timingCurve: bounceCurve)
                    LinearKeyframe(1, duration: 0.18, timingCurve: bounceCurve)
                }
                .id(context?.track.id)
        }
        .buttonStyle(.plain)
        .disabled(context == nil)
        .accessibilityLabel(isFavorite ? Text("track_context_remove_from_favorites") : Text("track_context_add_to_favorites"))
        .accessibilityAddTraits(isFavorite ? .isSelected : [])
        .accessibilityIdentifier("fullScreenPlayer.favorite")
    }

}

struct PlayerTrackContextRequest: Equatable {
    let trackID: String?
    let libraryRevision: Int?
    let playlistRevision: Int?
}

/// Playback position with drag-to-seek. While dragging it shows the target
/// position and seeks once on release, so audio does not stutter mid-drag.
private struct PlayerProgressBar: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(PlaybackPreferences.self) private var preferences: PlaybackPreferences?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubbing: Double?

    var body: some View {
        let duration = max(playback?.snapshot.duration ?? 0, 0)
        let position = min(scrubbing ?? playback?.snapshot.position ?? 0, duration)
        PlayerSliderInteraction { progress, onPress in
            VStack(spacing: 2) {
                PlayerSlider(
                    value: playback?.snapshot.position ?? 0,
                    upperBound: duration,
                    step: 10,
                    hitHeight: 24,
                    label: "player_seek",
                    preview: $scrubbing,
                    valueText: { Text(verbatim: "\(Self.format($0)) / \(Self.format(duration))") },
                    pressProgress: progress,
                    onInteractionChange: onPress,
                    onCommit: { playback?.seek(to: $0) }
                )
                .accessibilityIdentifier("fullScreenPlayer.progress")

                HStack {
                    Text(verbatim: Self.format(position))
                        .modifier(PlayerSliderFeedback(progress: progress, edge: .leading, verticalOffset: 4))
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)
                    if preferences?.showQualityBadge != false, let quality = playback?.item?.audioQuality {
                        // Moves with the time labels while seeking but keeps its own colours.
                        let movement = reduceMotion ? 0 : progress
                        PlayerQualityBadge(quality: quality)
                            .scaleEffect(x: 1 + movement * 0.03, y: 1 + movement * 0.10)
                            .offset(y: 4 * movement)
                    }
                    Text(verbatim: duration > 0 ? Self.format(duration) : "--:--")
                        .modifier(PlayerSliderFeedback(progress: progress, edge: .trailing, verticalOffset: 4))
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .font(.caption2.monospacedDigit().weight(.medium))
                .frame(minHeight: 28)
            }
        }
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(max(seconds, 0).rounded(.down))
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let remainder = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%d:%02d", minutes, remainder)
    }
}

private struct PlayerQualityBadge: View {
    let quality: PlaybackItem.AudioQuality

    @Environment(\.locale) private var locale
    @State private var showsDetails = false

    var body: some View {
        let (title, symbol) = switch quality.tier {
        case .lossy: (LocalizedStringKey("track_info_quality_lossy"), "music.note")
        case .lossless: (LocalizedStringKey("track_info_quality_lossless"), "waveform")
        case .hiRes: (LocalizedStringKey("track_info_quality_hi_res"), "bolt.fill")
        case .dsd: (LocalizedStringKey("track_info_quality_dsd"), "crown.fill")
        }
        Button { showsDetails = true } label: {
            Label(title, systemImage: symbol)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(.white.opacity(0.8))
                .background(.white.opacity(0.12), in: .rect(cornerRadius: 6))
                .padding(.bottom, 8)
                .frame(minHeight: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("fullScreenPlayer.qualityBadge")
        .alert(title, isPresented: $showsDetails) {
            Button("ok", role: .cancel) {}
        } message: {
            Text(verbatim: details)
        }
        .tint(Color.primary)
    }

    private var details: String {
        var lines: [String] = []
        if let sampleRate = quality.sampleRate {
            let rate = (Double(sampleRate) / 1_000).formatted(.number.precision(.fractionLength(0...3)).locale(locale))
            lines.append(String(localized: "track_info_sample_rate", locale: locale) + ": \(rate) kHz")
        }
        if let bitDepth = quality.bitDepth {
            lines.append(String(localized: "track_info_bit_depth", locale: locale) + ": \(bitDepth)")
        }
        if !quality.codec.isEmpty {
            lines.append(String(localized: "track_info_codec", locale: locale) + ": \(quality.codec)")
        }
        return lines.joined(separator: "\n")
    }
}

/// AirPlay and Bluetooth output picker.
private struct RoutePickerButton: UIViewRepresentable {
    let isAirPlayActive: Bool

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        let tint = isAirPlayActive ? UIColor(AirmedyColors.primaryColor) : UIColor.white.withAlphaComponent(0.7)
        uiView.tintColor = tint
        uiView.activeTintColor = tint
    }
}

#Preview {
    FullScreenPlayerView()
}
