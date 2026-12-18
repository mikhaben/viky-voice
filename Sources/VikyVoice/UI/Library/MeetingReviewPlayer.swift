import AVFoundation
import SwiftUI

struct MeetingReviewPlayer: View {
    let id: UUID
    let urls: [URL]
    let playback: LibraryPlaybackController
    let duration: TimeInterval?
    @State private var selectedPosition = 0.0
    @State private var scrubPosition: TimeInterval?
    @State private var isScrubbing = false

    private var isPlaying: Bool { playback.playingID == id }
    private var position: TimeInterval { scrubPosition ?? (isPlaying ? playback.elapsed : selectedPosition) }

    var body: some View {
        HStack(spacing: 10) {
            PlayGlyphButton(isPlaying: isPlaying) {
                if isPlaying {
                    playback.stop()
                } else {
                    let start = duration.map { selectedPosition < $0 ? selectedPosition : 0 } ?? 0
                    selectedPosition = 0
                    playback.play(id: id, urls: urls, startingAt: start)
                }
            }
            if let duration {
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
                .tint(.csVoice)
                Text(MeetingUIProjection.duration(duration))
            } else {
                PlaybackProgressBar(playback: playback)
            }
        }
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(Color.meetingSub)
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
