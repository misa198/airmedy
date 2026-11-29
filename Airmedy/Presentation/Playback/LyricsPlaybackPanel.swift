import SwiftUI
import Observation

struct LyricsPlaybackPanel<Header: View>: View {
    let player: PlaybackModel
    let service: LyricsService
    let selection: LyricsAuxiliarySelection
    let isVisible: Bool
    var immersive = false
    var contentInsets = EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
    var preloadedLyrics: PlaybackLyricsPreparation?
    var onAuxiliaryTracksChange: (LyricsAuxiliaryTracks?) -> Void = { _ in }
    @ViewBuilder let header: (LyricsAuxiliaryMenu?) -> Header

    @State private var localPreparation = PlaybackLyricsPreparation()

    var body: some View {
        let playback = player.snapshot
        let request = PlaybackLyricsPreparation.Request(playback)
        let requestToPrepare = preloadedLyrics == nil && (immersive || isVisible) ? request : nil
        let current = (preloadedLyrics ?? localPreparation).result(for: request)
        let menu = current?.prepared?.auxiliary.flatMap { tracks in
            tracks.isEmpty || !isVisible ? nil : LyricsAuxiliaryMenu(tracks: tracks, selection: selection)
        }
        VStack(spacing: 0) {
            if !immersive { header(menu) }
            LyricsPanel(player: player) { _ in
                if let request {
                    if let prepared = current?.prepared {
                        Group {
                            if immersive {
                                FullscreenLyricsView(content: prepared.content, credit: prepared.credit, auxiliary: prepared.auxiliary,
                                                     choices: selection.choices, playback: playback, isVisible: isVisible,
                                                     onSeek: { seconds, completion in
                                    player.seek(seconds, trackID: request.trackID, onCompletion: completion)
                                })
                                .transition(.identity)
                            } else {
                                PlaybackLyricsView(content: prepared.content, credit: prepared.credit, auxiliary: prepared.auxiliary,
                                                   choices: selection.choices, playback: playback, isVisible: isVisible,
                                                   onSeek: { seconds, completion in
                                    player.seek(seconds, trackID: request.trackID, onCompletion: completion)
                                })
                            }
                        }
                        .id(request)
                    } else if current != nil {
                        Text("lyrics.find.invalid").foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .scrollIndicators(.never, axes: .vertical)
            .padding(.leading, contentInsets.leading)
            .padding(.trailing, contentInsets.trailing)
        }
        .overlay(alignment: .topTrailing) {
            if immersive { header(menu) }
        }
        .onChange(of: current?.request, initial: true) { _, _ in
            onAuxiliaryTracksChange(current?.prepared?.auxiliary)
        }
        .task(id: requestToPrepare) {
            guard let requestToPrepare else { return }
            await localPreparation.prepare(requestToPrepare, using: service)
        }
    }
}

@Observable
final class PlaybackLyricsPreparation {
    struct Request: Hashable {
        let trackID: String
        let lyric: Lyric

        init?(_ playback: PlaybackSnapshot) {
            guard let track = playback.current, let lyric = playback.lyrics.lyric else { return nil }
            self.trackID = track.id
            self.lyric = lyric
        }
    }

    struct Result {
        let request: Request
        let prepared: PreparedPlaybackLyrics?
    }

    private var result: Result?

    func result(for request: Request?) -> Result? {
        result.flatMap { $0.request == request ? $0 : nil }
    }

    func prepare(_ request: Request, using service: LyricsService) async {
        guard result?.request != request else { return }
        result = nil
        do {
            let prepared = try await PreparedPlaybackLyrics.load(request.lyric, using: service)
            try Task.checkCancellation()
            result = Result(request: request, prepared: prepared)
        } catch {
            if !Task.isCancelled { result = Result(request: request, prepared: nil) }
        }
    }
}

nonisolated struct PreparedPlaybackLyrics: Sendable {
    let content: LyricsPlaybackContent
    let credit: AttributedString?
    let auxiliary: LyricsAuxiliaryTracks?

    @concurrent static func load(_ lyric: Lyric, using service: LyricsService) async throws -> Self {
        let content = try await service.playbackContent(lyric)
        let auxiliary: LyricsAuxiliaryTracks?
        switch content {
        case .timed(let timeline): auxiliary = try LyricsAuxiliaryTracks(timeline: timeline)
        case .plain: auxiliary = nil
        }
        return Self(content: content, credit: LyricsCreditRow.parse(lyric.credit), auxiliary: auxiliary)
    }
}
