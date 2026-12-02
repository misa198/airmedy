import AVKit
import SwiftUI

struct PlayerAirPlayOutput: Equatable {
    let name: String

    init?(portName: String) {
        let name = portName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.caseInsensitiveCompare("AirPlay") != .orderedSame else { return nil }
        self.name = name
    }

    var symbol: String? {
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
        case .lyrics: "text.bubble"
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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(PlaybackPreferences.self) private var preferences: PlaybackPreferences?
    @State private var panel: FullScreenPlayerPanel?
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

    private static let metadataButtonDiameter: CGFloat = 32
    private static let metadataButtonContentWidth: CGFloat = 36
    private static let metadataButtonHitSize: CGFloat = 44
    private static let metadataButtonTrailingInset =
        (metadataButtonHitSize + metadataButtonContentWidth) / 2 - metadataButtonDiameter

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let height = proxy.size.height + insets.top + insets.bottom
            let artworkReady = resolvedArtworkURL == playback?.item?.artworkURL
            let drag = playerDrag(height: height, contentOrigin: proxy.frame(in: .global).origin)
            content(size: proxy.size, drag: drag)
                .coordinateSpace(.named("fullScreenPlayerContent"))
                .contentShape(.rect)
                .background {
                    // Keep the backdrop's full bounds as the player moves away from the safe area edges.
                    FullScreenPlayerBackdrop(
                        artworkURL: preferences?.livingArtworkBackground == false ? nil : playback?.item?.artworkURL
                    )
                        .padding(EdgeInsets(top: -insets.top, leading: -insets.leading,
                                            bottom: -insets.bottom, trailing: -insets.trailing))
                }
                .offset(y: hasEntered || reduceMotion ? 0 : height)
                .offset(y: dragOffset)
                .gesture(drag, including: panel == .queue ? .subviews : .all)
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
        .environment(\.colorScheme, .dark)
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
        .accessibilityIdentifier("fullScreenPlayer")
        .accessibilityAction(.escape) { dismiss() }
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
        let spacing: CGFloat = wide ? 24 : isQueueReordering ? 0 : short ? 6 : 12
        let layout = wide ? AnyLayout(HStackLayout(spacing: spacing)) : AnyLayout(VStackLayout(spacing: spacing))
        let headerDrag: GestureMask = panel == .queue && !isQueueReordering ? .all : .subviews

        return VStack(spacing: 0) {
            grabber
                .contentShape(.rect)
                .gesture(drag, including: headerDrag)
            layout {
                mediaArea(short: short, drag: drag, headerDrag: headerDrag, queueInsets: queueInsets)
                VStack(spacing: short ? 6 : 18) {
                    PlayerProgressBar()
                        .id(playback?.item?.trackID)
                    transport(short: short)
                    SystemVolumeSlider()
                    secondaryActions
                }
                .frame(width: wide ? size.width * 0.4 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .geometryGroup()
                .offset(y: wide && isQueueReordering && !reduceMotion ? size.height : 0)
                .frame(height: !wide && isQueueReordering ? 0 : nil, alignment: .topLeading)
                .opacity(isQueueReordering ? 0 : 1)
                .allowsHitTesting(!isQueueReordering)
                .accessibilityHidden(isQueueReordering)
                .disabled(playback?.hasItem != true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, short ? 0 : 12)
        .frame(maxWidth: maxWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
    }

    private func mediaArea(short: Bool, drag: some Gesture, headerDrag: GestureMask, queueInsets: EdgeInsets) -> some View {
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
                    panelContent(panel, queueInsets: queueInsets)
                        .frame(height: max(size.height - compactSize - 8, 0), alignment: .top)
                        .clipped()
                        .padding(.leading, panel == .queue ? -queueInsets.leading : 0)
                        .padding(.trailing, panel == .queue ? -queueInsets.trailing : 0)
                        .padding(.top, compactSize + 8)
                        .transition(.opacity)
                }
                Color.clear.overlay(alignment: .topLeading) {
                    Button { selectPanel(nil) } label: {
                        artwork(size: cover.width)
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(compact)
                    .accessibilityHidden(!compact)
                    .accessibilityLabel(Text("close"))
                    .accessibilityIdentifier("fullScreenPlayer.compactArtwork")
                    .frame(width: cover.width, height: cover.height)
                    .geometryGroup()
                    .simultaneousGesture(drag, including: headerDrag)
                    .offset(x: coverX, y: cover.minY)
                    .animation(reduceMotion || compact ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.5),
                               value: status.isPaused)
                }

                if compact {
                    metadata(compact: true)
                        .padding(.leading, compactSize + 14)
                        .frame(height: compactSize)
                        .contentShape(.rect)
                        .simultaneousGesture(drag, including: headerDrag)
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
            .frame(width: 52, height: 3)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .accessibilityHidden(true)
    }

    private func artwork(size: CGFloat) -> some View {
        let transition = playback?.snapshot.artworkTransition
        return ArtworkCard(url: playback?.item?.artworkURL, maxPixelSize: 1024, cornerRadius: 14,
                           placeholderSize: size * 0.25, retainsArtworkWhileLoading: true,
                           replacementAnimation: transition.map { .easeInOut(duration: $0.duration) }) { url in
            if !hasEntered { resolvedArtworkURL = url }
        }
        .environment(\.airmedyColors, .dark)
        .compositingGroup()
        .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
    }

    private func metadata(compact: Bool) -> some View {
        let item = playback?.item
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
                    circleButton("star", label: "player_heart", alignment: .trailing)
                        .disabled(true)
                        .transition(.opacity)
                }
                circleButton("ellipsis", label: "player_more", alignment: compact ? .center : .leading)
                    .disabled(true)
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
        return HStack(spacing: 12) {
            transportButton("backward.fill", label: "player_previous") { playback?.previous() }
                .accessibilityIdentifier("fullScreenPlayer.previous")
            Button {
                playback?.togglePlayPause()
            } label: {
                PlayerPlayPauseIcon(isPlaying: isPlaying)
                    .font(.system(size: 44))
            }
            .buttonStyle(TransportTapStyle(showsPressFeedback: true))
            .accessibilityLabel(isPlaying ? Text("player_pause") : Text("player_play"))
            .accessibilityIdentifier("fullScreenPlayer.playPause")
            transportButton("forward.fill", label: "player_next") { playback?.next() }
                .accessibilityIdentifier("fullScreenPlayer.next")
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    private var secondaryActions: some View {
        let outputSymbol = airPlayOutput?.symbol
        return HStack(spacing: 0) {
            panelButton(.lyrics)
            RoutePickerButton()
                .frame(width: 44, height: 44)
                .scaleEffect(1.1)
                // Keep the native picker tappable while the app draws the active icon.
                .opacity(outputSymbol == nil ? 1 : 0.02)
                .overlay {
                    if let outputSymbol {
                        Image(systemName: outputSymbol)
                            .font(.title2.weight(.semibold))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(Text("player_cast"))
                .frame(maxWidth: .infinity)
            panelButton(.queue)
        }
        .overlay(alignment: .bottom) {
            if let airPlayOutput {
                HStack(spacing: 4) {
                    Text(verbatim: UIDevice.current.localizedModel)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "arrow.forward")
                        .accessibilityHidden(true)
                    Text(verbatim: airPlayOutput.name)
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
            .first(where: { $0.portType == .airPlay })
            .flatMap { PlayerAirPlayOutput(portName: $0.portName) }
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
                .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.22), value: selected)
                .contentShape(.rect)
                .overlay(alignment: .topTrailing) {
                    if target == .queue, !selected, queue.shuffle || queue.repeatMode != .off {
                        HStack(spacing: 3) {
                            if queue.shuffle { Image(systemName: "shuffle") }
                            if queue.repeatMode != .off {
                                Image(systemName: queue.repeatMode == .one ? "repeat.1" : "repeat")
                            }
                        }
                        .font(.system(size: 9, weight: .semibold))
                        .padding(5)
                        .background(.white.opacity(0.12), in: .capsule)
                        .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(target.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(target == .lyrics ? "fullScreenPlayer.lyrics" : "fullScreenPlayer.queue")
        .frame(maxWidth: .infinity)
    }

    private func panelContent(_ panel: FullScreenPlayerPanel, queueInsets: EdgeInsets) -> some View {
        let queue = playback?.snapshot.queue ?? PlaybackSnapshot.Queue()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(panel.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if panel == .queue {
                    toggleButton("shuffle", active: queue.shuffle, label: "player_shuffle") { playback?.toggleShuffle() }
                        .accessibilityIdentifier("fullScreenPlayer.shuffle")
                    toggleButton(queue.repeatMode == .one ? "repeat.1" : "repeat", active: queue.repeatMode != .off,
                                 label: repeatLabel(queue.repeatMode)) { playback?.cycleRepeatMode() }
                        .accessibilityIdentifier("fullScreenPlayer.repeat")
                }
            }
            .padding(.leading, panel == .queue ? queueInsets.leading : 0)
            .padding(.trailing, panel == .queue ? queueInsets.trailing : 0)
            if panel == .queue, let playback {
                PlayerQueuePanel(playback: playback, queue: queue, entries: playback.queueEntries,
                                 isPlaying: playback.isPlaying, rowInsets: queueInsets) { dragging in
                    guard panel == self.panel else { return }
                    withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.28)) {
                        isQueueReordering = dragging
                    }
                }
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

    private func transportButton(_ symbol: String, label: LocalizedStringResource,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 30))
        }
        .buttonStyle(TransportTapStyle())
        .accessibilityLabel(Text(label))
    }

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

    private func circleButton(_ symbol: String, label: LocalizedStringResource, alignment: Alignment) -> some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: Self.metadataButtonDiameter, height: Self.metadataButtonDiameter)
                .background(.white.opacity(0.15), in: .circle)
                .frame(width: Self.metadataButtonContentWidth, alignment: alignment)
                .frame(width: Self.metadataButtonHitSize, height: Self.metadataButtonHitSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

}

/// Playback position with drag-to-seek. While dragging it shows the target
/// position and seeks once on release, so audio does not stutter mid-drag.
private struct PlayerProgressBar: View {
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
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
                    Spacer()
                    Text(verbatim: duration > 0 ? Self.format(duration) : "--:--")
                        .modifier(PlayerSliderFeedback(progress: progress, edge: .trailing, verticalOffset: 4))
                }
                .font(.caption2.monospacedDigit().weight(.medium))
                .accessibilityHidden(true)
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

/// AirPlay and Bluetooth output picker.
private struct RoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.7)
        view.activeTintColor = UIColor(AirmedyColors.primaryColor)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// A darkened version of the current cover behind the player controls.
private struct FullScreenPlayerBackdrop: View {
    let artworkURL: URL?

    var body: some View {
        GeometryReader { proxy in
            LocalArtworkImage(url: artworkURL, maxPixelSize: 64, retainsArtworkWhileLoading: true) {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.12)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .blur(radius: 55, opaque: true)
            .overlay(.black.opacity(0.55))
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

#Preview {
    FullScreenPlayerView()
}
