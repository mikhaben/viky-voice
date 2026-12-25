import AVFoundation
import SwiftUI

enum PlaybackDurationState: Equatable, Sendable {
    case loading
    case loaded(TimeInterval)
    case unavailable

    var seconds: TimeInterval? {
        if case .loaded(let value) = self { return value }
        return nil
    }
}

struct MeetingReviewPlayer: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let id: UUID
    let urls: [URL]
    let playback: LibraryPlaybackController
    let durationState: PlaybackDurationState
    @State private var selectedPosition = 0.0
    @State private var scrubPosition: TimeInterval?
    @State private var isScrubbing = false

    private var isPlaying: Bool { playback.playingID == id }
    private var position: TimeInterval { scrubPosition ?? (isPlaying ? playback.elapsed : selectedPosition) }
    private var playbackError: String? {
        playback.playbackError?.id == id ? playback.playbackError?.message : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                PlayGlyphButton(isPlaying: isPlaying) {
                    if isPlaying {
                        playback.stop()
                    } else {
                        let start = durationState.seconds.map { selectedPosition < $0 ? selectedPosition : 0 } ?? 0
                        selectedPosition = 0
                        playback.play(id: id, urls: urls, startingAt: start)
                    }
                }
                switch durationState {
                case .loaded(let duration):
                    if position > 0 { Text(MeetingUIProjection.duration(position)) }
                    Slider(
                        value: Binding(
                            get: { min(position, duration) },
                            set: { value in
                                if isScrubbing { scrubPosition = value } else { seek(to: value) }
                            }),
                        in: 0...duration, onEditingChanged: updateScrubbing
                    ) {
                        Text("Playback position")
                    }
                    .labelsHidden()
                    .tint(theme.color(.accentFill, for: colorScheme))
                    Text(MeetingUIProjection.duration(duration))
                case .loading:
                    PlaybackProgressBar(playback: playback)
                case .unavailable:
                    if isPlaying {
                        PlaybackProgressBar(playback: playback)
                    } else {
                        Text("Audio duration unavailable")
                            .textRole(.caption)
                            .foregroundStyle(.ink(.faint))
                    }
                }
            }
            .textRole(.caption)
            .monospacedDigit()
            .foregroundStyle(.ink(.faint))
            if let playbackError {
                InlineStatus(.error, playbackError)
            }
        }
    }

    private func updateScrubbing(_ editing: Bool) {
        isScrubbing = editing
        if !editing, let scrubPosition {
            seek(to: scrubPosition)
            self.scrubPosition = nil
        }
    }

    private func seek(to position: TimeInterval) {
        if isPlaying {
            playback.play(id: id, urls: urls, startingAt: position)
        } else {
            selectedPosition = position
        }
    }

    static func playbackDuration(of urls: [URL]) async -> TimeInterval? {
        var longest: TimeInterval?
        for url in urls {
            let asset = AVURLAsset(url: url)
            guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 else {
                continue
            }
            longest = max(longest ?? 0, seconds)
        }
        return longest
    }
}
