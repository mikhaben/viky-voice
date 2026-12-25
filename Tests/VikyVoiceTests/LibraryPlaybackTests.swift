import Foundation
import Testing

@testable import VikyVoice

@MainActor
@Suite("Library playback")
struct LibraryPlaybackTests {
    @Test("a stopped two-player group does not wait for every delegate callback")
    func rejectedPlayerCannotKeepPlaybackAlive() {
        #expect(
            LibraryPlaybackController.shouldStopPlayback(
                scheduledStartPassed: true, isPlaying: [false, false]))
        #expect(
            !LibraryPlaybackController.shouldStopPlayback(
                scheduledStartPassed: false, isPlaying: [false, false]))
        #expect(
            !LibraryPlaybackController.shouldStopPlayback(
                scheduledStartPassed: true, isPlaying: [true, false]))
    }

    @Test("one and two retained files share one playback state and stop together")
    func oneAndTwoFileLifecycle() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "library-playback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let shorter = root.appending(path: "microphone.caf")
        let longer = root.appending(path: "system.caf")
        try writeMeetingPlaybackCAF(to: shorter, frames: 8_000)
        try writeMeetingPlaybackCAF(to: longer, frames: 16_000)

        let firstID = UUID()
        let secondID = UUID()
        let playback = LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init)
        playback.play(id: firstID, urls: [shorter])
        #expect(playback.playingID == firstID)
        #expect(playback.duration == 0.5)

        playback.play(id: secondID, urls: [shorter, longer])
        #expect(playback.playingID == secondID)
        #expect(playback.duration == 1)

        playback.stop()
        #expect(playback.playingID == nil)
        #expect(playback.progress == 0)
        #expect(playback.elapsed == 0)
        #expect(playback.duration == 0)
    }

    @Test("seeking starts at a shared position and can play past a shorter stem")
    func seeksAcrossRetainedStems() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "library-playback-seek-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let shorter = root.appending(path: "microphone.caf")
        let longer = root.appending(path: "system.caf")
        try writeMeetingPlaybackCAF(to: shorter, frames: 8_000)
        try writeMeetingPlaybackCAF(to: longer, frames: 16_000)

        let id = UUID()
        let playback = LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init)
        defer { playback.stop() }
        playback.play(id: id, urls: [shorter, longer], startingAt: 0.25)
        #expect(playback.playingID == id)
        #expect(playback.elapsed == 0.25)
        #expect(playback.progress == 0.25)

        playback.play(id: id, urls: [shorter, longer], startingAt: 0.75)
        #expect(playback.playingID == id)
        #expect(playback.duration == 1)
        #expect(playback.elapsed == 0.75)

        playback.play(id: id, urls: [shorter, longer], startingAt: 1)
        #expect(playback.playingID == nil)
    }
}
