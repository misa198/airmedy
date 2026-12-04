import SwiftUI

struct MiniPlayerSwipe {
    enum Action: Equatable {
        case previous, next
    }

    private(set) var isHorizontal: Bool
    var distance: CGFloat

    static let minimumDistance: CGFloat = 12

    init?(translation: CGSize) {
        guard let axis = FullScreenPlayerSwipe.Axis(translation: translation) else { return nil }
        isHorizontal = axis == .horizontal
        distance = translation.width
    }

    var metadataOffset: CGFloat {
        isHorizontal ? min(max(distance, -40), 40) : 0
    }

    mutating func cancel() {
        isHorizontal = false
    }

    func action(at end: CGFloat, horizontalVelocity: CGFloat) -> Action? {
        let distance = abs(end)
        guard isHorizontal,
              distance >= 32 || (distance >= Self.minimumDistance && abs(horizontalVelocity) >= 1_200)
        else { return nil }
        return end < 0 ? .next : .previous
    }

    func release(at end: CGFloat, horizontalVelocity: CGFloat) -> (offset: CGFloat, action: Action?) {
        var swipe = self
        swipe.distance = end
        return (swipe.metadataOffset, action(at: end, horizontalVelocity: horizontalVelocity))
    }
}

/// The mini player rendered in the tab bar's bottom accessory.
///
/// The system places it above the tab bar (`.expanded`) or inline beside the
/// minimized tab bar (`.inline`); the layout adapts to that placement.
/// Tapping the track area opens the full screen player.
struct MiniPlayerView: View {
    private struct PendingTrackSwipe {
        let id = UUID()
        let trackID: String
        let offset: CGFloat
        let command: Task<String?, Never>
    }

    var onExpand: () -> Void = {}

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.locale) private var locale
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.airmedyColors) private var colors
    @GestureState private var isDragging = false
    @State private var swipe: MiniPlayerSwipe?
    @State private var pendingTrackSwipe: PendingTrackSwipe?
    @State private var metadataReturn: FullScreenPlayerMetadataReturn?

    var body: some View {
        HStack(spacing: 4) {
            Button {
                guard !isDragging, swipe == nil else { return }
                onExpand()
            } label: {
                HStack(spacing: 12) {
                    artwork
                    metadata
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu {
                if let trackID = playback?.item?.trackID {
                    LibraryMenuItems(items: LibraryTrackMenuItems.moodRadio(trackID: trackID, playback: playback, locale: locale))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("full_screen_player"))
            .accessibilityIdentifier("miniPlayer.expand")
            .accessibilityActions {
                if playback?.hasItem == true, placement == .inline {
                    Button("player_previous") { playback?.previous() }
                }
            }

            controls
        }
        .padding(.horizontal, 12)
        .onChange(of: isDragging) { _, dragging in
            guard !dragging, let swipe else { return }
            self.swipe = nil
            if swipe.isHorizontal { returnMetadata(from: swipe.metadataOffset) }
        }
        .onChange(of: placement) {
            swipe?.cancel()
            pendingTrackSwipe = nil
            metadataReturn = nil
        }
        .onChange(of: playback?.item?.trackID) { _, trackID in
            if let pendingTrackSwipe, trackID != pendingTrackSwipe.trackID {
                returnMetadata(from: pendingTrackSwipe.offset)
            } else if let swipe, swipe.isHorizontal {
                self.swipe?.cancel()
                returnMetadata(from: swipe.metadataOffset)
            }
        }
        .task(id: pendingTrackSwipe?.id) { [pending = pendingTrackSwipe] in
            guard let pending else { return }
            let trackID = await pending.command.value
            guard !Task.isCancelled, pendingTrackSwipe?.id == pending.id else { return }
            if trackID == pending.trackID { returnMetadata(from: pending.offset) }
        }
        .task(id: metadataReturn?.start) { [start = metadataReturn?.start] in
            guard let start else { return }
            try? await Task.sleep(for: .seconds(FullScreenPlayerMetadataReturn.duration))
            guard !Task.isCancelled, metadataReturn?.start == start else { return }
            metadataReturn = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
    }

    private var metadata: some View {
        let item = playback?.item
        return TimelineView(.animation(paused: metadataReturn == nil || reduceMotion)) { context in
            let offset = metadataReturn?.offset(at: context.date) ?? pendingTrackSwipe?.offset ?? swipe?.metadataOffset ?? 0
            VStack(alignment: .leading, spacing: 0) {
                if let item {
                    PlayerMarqueeText(text: item.title)
                        .font(.subheadline.weight(.bold))
                        .id(item.title)
                    PlayerMarqueeText(text: item.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .id(item.artist)
                } else {
                    Text("mini_player_not_playing")
                        .font(.subheadline.weight(.medium))
                }
            }
            .id(item?.trackID)
            .transition(.identity)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: reduceMotion ? 0 : offset)
            .clipped()
        }
        .contentShape(.rect)
        .simultaneousGesture(swipeGesture, isEnabled: item != nil)
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: MiniPlayerSwipe.minimumDistance, coordinateSpace: .global)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                if swipe == nil {
                    swipe = MiniPlayerSwipe(translation: value.translation)
                } else {
                    swipe?.distance = value.translation.width
                }
                if swipe?.isHorizontal == true {
                    pendingTrackSwipe = nil
                    metadataReturn = nil
                }
            }
            .onEnded { value in
                let release = swipe?.release(at: value.translation.width, horizontalVelocity: value.velocity.width)
                swipe = nil
                guard let release, let action = release.action, let playback, let trackID = playback.item?.trackID else {
                    if let release, release.offset != 0 { returnMetadata(from: release.offset) }
                    return
                }
                UISelectionFeedbackGenerator().selectionChanged()
                let command = action == .next ? playback.next() : playback.previous()
                if !reduceMotion, release.offset != 0 {
                    pendingTrackSwipe = PendingTrackSwipe(trackID: trackID, offset: release.offset, command: command)
                }
            }
    }

    private func returnMetadata(from offset: CGFloat) {
        pendingTrackSwipe = nil
        guard !reduceMotion, offset != 0 else { return }
        metadataReturn = FullScreenPlayerMetadataReturn(origin: offset, start: .now)
    }

    private var artwork: some View {
        let shape = RoundedRectangle(cornerRadius: 6)

        return LocalArtworkImage(url: playback?.item?.artworkURL, maxPixelSize: 96, retainsArtworkWhileLoading: true) {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: "music.note")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(colors.borderGlass, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var controls: some View {
        let hitWidth: CGFloat = 38
        return HStack(spacing: 0) {
            if placement != .inline {
                PlayerTransportButton(control: .previous, iconSize: 16, hitWidth: hitWidth) { playback?.previous() }
                    .accessibilityIdentifier("miniPlayer.previous")
            }

            PlayerTransportButton(control: .playPause, iconSize: 22, hitWidth: hitWidth, isPlaying: playback?.isPlaying == true) {
                playback?.togglePlayPause()
            }
            .accessibilityIdentifier("miniPlayer.playPause")

            PlayerTransportButton(control: .next, iconSize: 16, hitWidth: hitWidth) { playback?.next() }
                .accessibilityIdentifier("miniPlayer.next")
        }
        .disabled(playback?.hasItem != true)
    }
}

#Preview {
    TabView {
        Tab("Home", systemImage: "house") { Color.clear }
    }
    .tabViewBottomAccessory { MiniPlayerView() }
}
