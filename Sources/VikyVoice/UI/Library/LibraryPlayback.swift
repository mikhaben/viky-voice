import AVFoundation
import AppKit
import SwiftUI

/// Owns the library's active playback. A recording supplies one player; a meeting supplies one
/// player per retained source stem. The controller stops the group only after every player ends.
@MainActor
@Observable
final class LibraryPlaybackController: NSObject, AVAudioPlayerDelegate {
    private(set) var playingID: UUID?
    private(set) var progress: Double = 0
    private(set) var elapsed: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    private var players: [AVAudioPlayer] = []
    private var activePlayerIDs: Set<ObjectIdentifier> = []
    private var finishedPlayerIDs: Set<ObjectIdentifier> = []
    private var scheduledStartTime: TimeInterval?
    private var progressTask: Task<Void, Never>?

    static func shouldStopPlayback(scheduledStartPassed: Bool, isPlaying: [Bool]) -> Bool {
        scheduledStartPassed && isPlaying.allSatisfy { !$0 }
    }

    func play(id: UUID, urls: [URL], startingAt position: TimeInterval = 0) {
        stop()
        let loadedPlayers = urls.compactMap { try? AVAudioPlayer(contentsOf: $0) }
        let start = max(0, position)
        let playable = start == 0 ? loadedPlayers : loadedPlayers.filter { start < $0.duration }
        guard !playable.isEmpty else { return }
        for player in playable {
            player.delegate = self
            player.currentTime = start
            player.prepareToPlay()
        }
        players = playable
        activePlayerIDs = Set(playable.map(ObjectIdentifier.init))
        finishedPlayerIDs = []
        playingID = id
        duration = loadedPlayers.map(\.duration).max() ?? 0
        elapsed = start
        progress = duration > 0 ? start / duration : 0
        startPlayers()
        startProgressTask()
    }

    func restart() {
        guard !players.isEmpty else { return }
        for player in players { player.currentTime = 0 }
        finishedPlayerIDs.removeAll()
        startPlayers()
        tick()
    }

    func stop() {
        for player in players { player.stop() }
        players.removeAll()
        activePlayerIDs.removeAll()
        finishedPlayerIDs.removeAll()
        scheduledStartTime = nil
        progressTask?.cancel()
        progressTask = nil
        playingID = nil
        progress = 0
        elapsed = 0
        duration = 0
    }

    private func startPlayers() {
        guard !players.isEmpty else { return }
        NotificationCenter.default.post(name: BluetoothMicReuse.playbackStarting, object: nil)
        if players.count == 1 {
            scheduledStartTime = nil
            _ = players[0].play()
        } else {
            // Keep semantic microphone/system lanes separate while starting them against one
            // device clock. The lead is the settled Parrot playback value.
            let clock = players.compactMap { $0.deviceCurrentTime }.first ?? 0
            let startAt = clock + 0.08
            scheduledStartTime = startAt
            for player in players { _ = player.play(atTime: startAt) }
        }
    }

    private func startProgressTask() {
        progressTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.playingID != nil {
                self.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func tick() {
        guard !players.isEmpty else { return }
        if let scheduledStartTime,
            let player = players.first,
            player.deviceCurrentTime >= scheduledStartTime
        {
            self.scheduledStartTime = nil
        }
        elapsed = players.map(\.currentTime).max() ?? 0
        progress = duration > 0 ? min(1, elapsed / duration) : 0
        if Self.shouldStopPlayback(
            scheduledStartPassed: scheduledStartTime == nil,
            isPlaying: players.map(\.isPlaying))
        {
            stop()
        }
    }

    private func playerDidFinish(_ id: ObjectIdentifier) {
        guard activePlayerIDs.contains(id) else { return }
        finishedPlayerIDs.insert(id)
        if finishedPlayerIDs.count == players.count { stop() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in self?.playerDidFinish(id) }
    }
}

/// The 28×28 violet-tinted play/stop button shared by Recordings and Meetings.
struct PlayGlyphButton: View {
    let isPlaying: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.csVoice)
                .frame(width: 28, height: 28)
                .glassHoverHighlight(cornerRadius: 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.csVoice.opacity(0.14)))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(
                        Color.csVoice.opacity(0.25), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .help(isPlaying ? "Stop playback" : "Play recording")
        .accessibilityLabel(isPlaying ? "Stop playback" : "Play recording")
    }
}

/// The compact violet duration readout shared by the two library playback treatments.
struct DurationChip: View {
    let seconds: TimeInterval
    var elapsed: TimeInterval? = nil

    var body: some View {
        Text(elapsed.map { "\(mmss($0)) / \(mmss(seconds))" } ?? mmss(seconds))
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.csVoice)
            .padding(.vertical, 1)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.csVoice.opacity(0.14)))
            .padding(.bottom, 2)
    }
}

/// The thin violet progress bar shared by Recordings and Meetings.
struct PlaybackProgressBar: View {
    let playback: LibraryPlaybackController

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.csWell)
                Capsule().fill(Color.csVoice)
                    .frame(width: max(3, geo.size.width * playback.progress))
            }
        }
        .frame(height: 4)
    }
}
