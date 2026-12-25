import AVFoundation
import AppKit
import SwiftUI

struct LibraryPlaybackError: Equatable, Sendable {
    let id: UUID
    let message: String
}

protocol LibraryAudioPlayer: AnyObject {
    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get set }
    var deviceCurrentTime: TimeInterval { get }
    var isPlaying: Bool { get }
    var delegate: (any AVAudioPlayerDelegate)? { get set }
    @discardableResult func prepareToPlay() -> Bool
    @discardableResult func play() -> Bool
    @discardableResult func play(atTime time: TimeInterval) -> Bool
    func stop()
}

extension AVAudioPlayer: LibraryAudioPlayer {}

@MainActor
@Observable
final class LibraryPlaybackController: NSObject, AVAudioPlayerDelegate {
    private(set) var playingID: UUID?
    private(set) var progress: Double = 0
    private(set) var elapsed: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var playbackError: LibraryPlaybackError?

    private let makePlayer: (@MainActor (URL) throws -> any LibraryAudioPlayer)?
    private var players: [any LibraryAudioPlayer] = []
    private var activePlayerIDs: Set<ObjectIdentifier> = []
    private var finishedPlayerIDs: Set<ObjectIdentifier> = []
    private var scheduledStartTime: TimeInterval?
    private var progressTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0

    init(
        makePlayer: (@MainActor (URL) throws -> any LibraryAudioPlayer)? = nil
    ) {
        self.makePlayer = makePlayer
        super.init()
    }

    static func shouldStopPlayback(scheduledStartPassed: Bool, isPlaying: [Bool]) -> Bool {
        scheduledStartPassed && isPlaying.allSatisfy { !$0 }
    }

    func clearError() {
        playbackError = nil
    }

    func play(id: UUID, urls: [URL], startingAt position: TimeInterval = 0) {
        stop()
        playbackError = nil
        let start = max(0, position)
        if let makePlayer {
            let existing = LibraryAudioLoader.existingURLs(urls)
            guard !existing.isEmpty else {
                playbackError = LibraryPlaybackError(id: id, message: "Audio file is missing.")
                return
            }
            let loadedPlayers = existing.compactMap { try? makePlayer($0) }
            guard !loadedPlayers.isEmpty else {
                playbackError = LibraryPlaybackError(id: id, message: "Couldn’t play this audio file.")
                return
            }
            let playable = start == 0 ? loadedPlayers : loadedPlayers.filter { start < $0.duration }
            guard !playable.isEmpty else { return }
            for player in playable {
                player.delegate = self
                player.currentTime = start
                player.prepareToPlay()
            }
            beginLoadedPlayback(
                id: id,
                playable: playable,
                maxDuration: loadedPlayers.map(\.duration).max() ?? 0,
                start: start
            )
            return
        }

        guard !urls.isEmpty else {
            playbackError = LibraryPlaybackError(id: id, message: "Audio file is missing.")
            return
        }
        loadGeneration &+= 1
        let activeGeneration = loadGeneration
        playingID = id
        elapsed = start
        progress = 0
        duration = 0
        loadTask = Task { @MainActor [weak self] in
            let loaded = await LibraryAudioLoader.loadPlayers(urls: urls, startingAt: start)
            guard !Task.isCancelled, let self, self.loadGeneration == activeGeneration else { return }
            self.loadTask = nil
            guard loaded.existingCount > 0 else {
                self.stop()
                self.playbackError = LibraryPlaybackError(id: id, message: "Audio file is missing.")
                return
            }
            guard !loaded.players.isEmpty else {
                self.stop()
                if start == 0 {
                    self.playbackError = LibraryPlaybackError(id: id, message: "Couldn’t play this audio file.")
                }
                return
            }
            for player in loaded.players {
                player.delegate = self
            }
            self.beginLoadedPlayback(
                id: id,
                playable: loaded.players,
                maxDuration: loaded.players.map(\.duration).max() ?? 0,
                start: start
            )
        }
    }

    private func beginLoadedPlayback(
        id: UUID,
        playable: [any LibraryAudioPlayer],
        maxDuration: TimeInterval,
        start: TimeInterval
    ) {
        players = playable
        activePlayerIDs = Set(playable.map(ObjectIdentifier.init))
        finishedPlayerIDs = []
        playingID = id
        duration = maxDuration
        elapsed = start
        progress = duration > 0 ? start / duration : 0
        startPlayers()
        startProgressTask()
    }

    func stop() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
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

struct PlayGlyphButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPlaying: Bool
    let action: () -> Void
    @State private var hovering = false

    private var activeHover: Bool { isEnabled && hovering }

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 10 : 8
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Button(action: action) {
            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                .iconRole(.control)
                .foregroundStyle(isPlaying ? .ink(.onAccent) : .ink(.accent))
                .frame(width: 30, height: 30)
                .background {
                    if isPlaying {
                        shape.fill(.fill(.accentFill))
                    } else {
                        shape.fill(activeHover ? .fill(.controlHover) : .fill(.control))
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        isPlaying
                            ? theme.color(.topHighlight, for: colorScheme)
                            : theme.color(.rim, for: colorScheme),
                        lineWidth: 1
                    )
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerStyle(isEnabled ? .link : nil)
        .onHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: activeHover)
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isPlaying)
        .help(isPlaying ? "Stop playback" : "Play recording")
        .accessibilityLabel(isPlaying ? "Stop playback" : "Play recording")
    }
}

struct DurationChip: View {
    @Environment(\.theme) private var theme
    let seconds: TimeInterval
    var elapsed: TimeInterval? = nil

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 8 : 6
        Text(elapsed.map { "\(mmss($0)) / \(mmss(seconds))" } ?? mmss(seconds))
            .textRole(.caption)
            .monospacedDigit()
            .foregroundStyle(.ink(.accent))
            .padding(.vertical, 2)
            .padding(.horizontal, 7)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(theme.id == .folio ? .fill(.badgeFill) : .fill(.selected))
            )
            .padding(.bottom, 2)
    }
}

struct PlaybackProgressBar: View {
    let playback: LibraryPlaybackController

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.fill(.well))
                Capsule().fill(.fill(.accentFill))
                    .frame(width: max(3, geo.size.width * playback.progress))
            }
        }
        .frame(height: 4)
    }
}
