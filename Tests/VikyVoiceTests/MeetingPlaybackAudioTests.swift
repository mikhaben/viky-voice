import AVFoundation
import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

private enum MeetingPlaybackTestError: Error {
    case fixtureAudioUnavailable
    case forcedEncodingFailure
}

/// Writes a small valid 16 kHz mono CAF fixture. The frame count is deliberately a test fixture,
/// not a production limit.
func writeMeetingPlaybackCAF(to url: URL, frames: AVAudioFrameCount = 16_000, amplitude: Float = 0) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
    else {
        throw MeetingPlaybackTestError.fixtureAudioUnavailable
    }
    buffer.frameLength = frames
    if let samples = buffer.floatChannelData?[0] {
        for index in 0..<Int(frames) { samples[index] = amplitude }
    }
    let file = try AVAudioFile(
        forWriting: url, settings: format.settings,
        commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
}

private func inProgressPlaybackFiles(in directory: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?.filter {
            $0.lastPathComponent.hasSuffix("-inprogress.m4a")
        } ?? []
}

func removePlaybackPendingKey(from meetingJSON: URL) throws {
    guard
        var object = try JSONSerialization.jsonObject(
            with: Data(contentsOf: meetingJSON)) as? [String: Any]
    else {
        throw MeetingPlaybackTestError.fixtureAudioUnavailable
    }
    object.removeValue(forKey: "playbackPendingSources")
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: meetingJSON, options: .atomic)
}

@Suite("Meeting playback audio")
struct MeetingPlaybackAudioTests {
    @Test("a torn encode never replaces a good canonical stem")
    func tornEncodePreservesCanonicalDestination() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-atomic-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "system.caf")
        let destination = root.appending(path: "system.m4a")
        try writeMeetingPlaybackCAF(to: source)
        try writeMeetingPlaybackCAF(to: destination, frames: 8_000)
        let original = try Data(contentsOf: destination)

        do {
            try await MeetingPlaybackAudio.encode(
                source: source, destination: destination,
                transcode: { _, temporary in
                    try Data("torn-aac".utf8).write(to: temporary)
                    throw MeetingPlaybackTestError.forcedEncodingFailure
                })
            Issue.record("the injected encoder should fail")
        } catch MeetingPlaybackTestError.forcedEncodingFailure {
            // expected
        }

        let remaining = try Data(contentsOf: destination)
        #expect(remaining == original)
        #expect(inProgressPlaybackFiles(in: root).isEmpty)
    }

    @Test("a successful encode commits a readable canonical stem and leaves no temporary sibling")
    func successfulEncodeCommitsCanonicalStem() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-success-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "microphone.caf")
        let destination = root.appending(path: "microphone.m4a")
        try writeMeetingPlaybackCAF(to: source)

        try await MeetingPlaybackAudio.encode(source: source, destination: destination)

        let file = try AVAudioFile(forReading: destination)
        #expect(file.length > 0)
        #expect(inProgressPlaybackFiles(in: root).isEmpty)
    }
}

@MainActor
@Suite("Meeting playback store")
struct MeetingPlaybackStoreTests {
    @Test("completed meetings derive both stems before CAF cleanup")
    func completedDerivesStemsBeforeCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-finish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .microphone))

        let settled = try await store.finish(
            entry,
            result: MeetingResult(
                state: .completed, durationSeconds: 1, segments: [],
                archiveContainsFrames: [.system: true, .microphone: true]))
        _ = try await store.releaseRecoveryAudio(settled)

        #expect(
            FileManager.default.fileExists(atPath: store.directory(for: entry.id).appending(path: "system.m4a").path))
        #expect(
            FileManager.default.fileExists(
                atPath: store.directory(for: entry.id).appending(path: "microphone.m4a").path))
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .microphone).path))
        #expect(store.playbackURLs(for: store.entries[0]).map(\.lastPathComponent) == ["system.m4a", "microphone.m4a"])
        #expect(store.entries[0].playbackPendingSources == nil)
    }

    @Test("one stem failure preserves every CAF and the pending source set")
    func derivativeFailurePreservesAllRecoveryAudio() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(
            rootURL: root,
            playbackEncoder: { source, destination in
                if source.lastPathComponent == "system.caf" {
                    throw MeetingPlaybackTestError.forcedEncodingFailure
                }
                try await MeetingPlaybackAudio.encode(source: source, destination: destination)
            })
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .microphone))

        try await store.finish(
            entry,
            result: MeetingResult(
                state: .completed, durationSeconds: 1, segments: [],
                archiveContainsFrames: [.system: true, .microphone: true]))

        let saved = try #require(store.entries.first)
        #expect(saved.playbackPendingSources == [.microphone, .system])
        #expect(saved.cleanupPending == false)
        #expect(saved.hasRecoveryAudio)
        #expect(saved.errorMessage == nil)
        #expect(saved.playbackErrorMessage?.localizedCaseInsensitiveContains("playback") == true)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .microphone).path))
        #expect(
            FileManager.default.fileExists(
                atPath: store.directory(for: entry.id).appending(path: "microphone.m4a").path))
        #expect(
            !FileManager.default.fileExists(atPath: store.directory(for: entry.id).appending(path: "system.m4a").path))
    }

    @Test("reload clears only the playback error after a source failure recovers")
    func reloadClearsPlaybackErrorWithoutLosingSourceError() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-error-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let failingStore = MeetingStore(
            rootURL: root,
            playbackEncoder: { _, _ in
                throw MeetingPlaybackTestError.forcedEncodingFailure
            })
        let entry = try await failingStore.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(to: failingStore.archiveURL(for: entry.id, source: .system))
        let sourceFailure = EngineFailure(
            module: .stt, kind: .recoverable, code: "source-failed", message: "source STT failed")
        try await failingStore.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 1, segments: [],
                sourceFailures: [.system: sourceFailure], archiveContainsFrames: [.system: true]))

        let failed = try #require(failingStore.entries.first)
        #expect(failed.errorMessage == "Speech recognition failed.")
        #expect(failed.playbackErrorMessage != nil)

        let recoveredStore = MeetingStore(rootURL: root)
        await recoveredStore.load()
        let recovered = try #require(recoveredStore.entries.first)
        #expect(recovered.errorMessage == "Speech recognition failed.")
        #expect(recovered.playbackErrorMessage == nil)
        #expect(recoveredStore.playbackURLs(for: recovered).count == 1)
        #expect(FileManager.default.fileExists(atPath: recoveredStore.archiveURL(for: entry.id, source: .system).path))
    }

    @Test("load removes only exact UUID playback residue")
    func loadRemovesOnlyMatchingPlaybackResidue() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-residue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        let directory = store.directory(for: entry.id)
        let matching = directory.appending(path: "\(UUID().uuidString)-inprogress.m4a")
        let nearMiss = directory.appending(path: "\(UUID().uuidString)-inprogress.m4a.bak")
        try Data([1]).write(to: matching)
        try Data([2]).write(to: nearMiss)

        let loaded = MeetingStore(rootURL: root)
        await loaded.load()

        #expect(!FileManager.default.fileExists(atPath: matching.path))
        #expect(FileManager.default.fileExists(atPath: nearMiss.path))
    }

    @Test("load retries pending stems before resuming CAF cleanup")
    func loadRetriesPendingBeforeCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-pending-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var pending = entry
        pending.state = .completed
        pending.hasSystemAudio = true
        pending.hasRecoveryAudio = true
        pending.playbackPendingSources = [.system]
        pending.cleanupPending = true
        pending.cleanupSources = [.system]
        try await store.persist(pending)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))

        let loaded = MeetingStore(rootURL: root)
        await loaded.load()

        let saved = try #require(loaded.entries.first)
        #expect(saved.playbackPendingSources == nil)
        #expect(saved.cleanupPending == false)
        #expect(!FileManager.default.fileExists(atPath: loaded.archiveURL(for: entry.id, source: .system).path))
        #expect(loaded.playbackURLs(for: saved).count == 1)
    }

    @Test("load migrates an older partial meeting with retained CAF audio")
    func loadMigratesOlderPartialMeeting() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-migration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var partial = entry
        partial.state = .partial
        try await store.persist(partial)
        try removePlaybackPendingKey(from: store.directory(for: entry.id).appending(path: "meeting.json"))
        try FileManager.default.removeItem(at: store.directory(for: entry.id).appending(path: ".recording"))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))

        let loaded = MeetingStore(rootURL: root)
        await loaded.load()

        let saved = try #require(loaded.entries.first)
        #expect(saved.playbackPendingSources == nil)
        #expect(saved.state == .partial)
        #expect(FileManager.default.fileExists(atPath: loaded.archiveURL(for: entry.id, source: .system).path))
        #expect(loaded.playbackURLs(for: saved).count == 1)
    }

    @Test("legacy cleanup derives a stem before deleting its last CAF")
    func legacyCleanupDerivesStemBeforeDeletion() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-legacy-cleanup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var pending = entry
        pending.state = .completed
        pending.cleanupPending = true
        pending.cleanupSources = [.system]
        try await store.persist(pending)
        try removePlaybackPendingKey(from: store.directory(for: entry.id).appending(path: "meeting.json"))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try Data().write(to: store.directory(for: entry.id).appending(path: ".recording"))

        let loaded = MeetingStore(rootURL: root)
        await loaded.load()

        let saved = try #require(loaded.entries.first)
        #expect(saved.cleanupPending == false)
        #expect(saved.playbackPendingSources == nil)
        #expect(saved.playbackErrorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: loaded.playbackURL(for: entry.id, source: .system).path))
        #expect(!FileManager.default.fileExists(atPath: loaded.archiveURL(for: entry.id, source: .system).path))
    }

    @Test("an older completed meeting without CAF or stem has no playback target")
    func oldCompletedMeetingHasNoFakePlayback() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-old-completed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var completed = entry
        completed.state = .completed
        completed.hasSystemAudio = true
        completed.hasRecoveryAudio = true
        try await store.persist(completed)
        try removePlaybackPendingKey(from: store.directory(for: entry.id).appending(path: "meeting.json"))
        try FileManager.default.removeItem(at: store.directory(for: entry.id).appending(path: ".recording"))
        try Data([1, 2, 3]).write(to: store.playbackURL(for: entry.id, source: .system))

        let loaded = MeetingStore(rootURL: root)
        await loaded.load()

        #expect(loaded.playbackURLs(for: try #require(loaded.entries.first)).isEmpty)
    }

    @Test("load keeps a cleanup entry when CAF disposal fails")
    func loadKeepsCleanupEntryWhenDisposalFails() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-cleanup-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var pending = entry
        pending.state = .completed
        pending.cleanupPending = true
        pending.cleanupSources = [.system]
        try await store.persist(pending)
        try FileManager.default.removeItem(at: store.directory(for: entry.id).appending(path: ".recording"))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try writeMeetingPlaybackCAF(to: store.playbackURL(for: entry.id, source: .system))

        let loaded = MeetingStore(rootURL: root, disposer: AlwaysFailingMeetingDisposer())
        await loaded.load()

        #expect(loaded.entries.count == 1)
        #expect(loaded.entries[0].cleanupPending)
        #expect(!loaded.loadIssues.isEmpty)
        #expect(FileManager.default.fileExists(atPath: loaded.archiveURL(for: entry.id, source: .system).path))
    }

    @Test("replay derives a missing stem before deleting its CAF")
    func replayDerivesStemBeforeCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-replay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var persisted = entry
        persisted.state = .partial
        persisted.hasSystemAudio = true
        persisted.hasRecoveryAudio = true
        persisted.segments = [MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "old")!]
        try await store.persist(persisted)
        try FileManager.default.removeItem(at: store.directory(for: entry.id).appending(path: ".recording"))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        let replacement = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "new")!

        try await store.replaceReplay(
            persisted,
            result: MeetingResult(state: .completed, durationSeconds: 1, segments: [replacement]),
            sources: [.system])

        let saved = try #require(store.entries.first)
        #expect(saved.segments == [replacement])
        #expect(saved.state == .completed)
        #expect(saved.playbackPendingSources == nil)
        #expect(saved.playbackErrorMessage == nil)
        #expect(
            FileManager.default.fileExists(atPath: store.directory(for: entry.id).appending(path: "system.m4a").path))
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
    }
}

@MainActor
@Suite("Meeting playback coordinator", IsolatedSettings())
struct MeetingPlaybackCoordinatorTests {
    @Test("completed playback derivation failure remains visible and recoverable")
    func completedPlaybackFailureRemainsRecoverable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-playback-coordinator-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let appState = AppState()
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: appState,
            store: store,
            makeEnhancementRunner: { _ in NoopPlaybackEnhancementRunner() },
            makeSession: { _, _, _ in
                CompletedInvalidArchiveMeetingSession()
            })

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()

        let saved = try #require(store.entries.first)
        #expect(saved.state == .completed)
        #expect(saved.playbackPendingSources == [.system])
        #expect(saved.errorMessage == nil)
        #expect(saved.playbackErrorMessage?.localizedCaseInsensitiveContains("playback") == true)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: .system).path))
    }
}

@MainActor
private final class NoopPlaybackEnhancementRunner: MeetingEnhancementRunning {
    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry {
        entry
    }
}

private struct AlwaysFailingMeetingDisposer: MeetingFileDisposing {
    func dispose(_ url: URL, toTrash: Bool) async throws {
        throw MeetingPlaybackTestError.forcedEncodingFailure
    }
}

private actor CompletedInvalidArchiveMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }

    func start(_ request: MeetingStartRequest) async throws {
        try Data([1, 2, 3]).write(to: request.systemAudioURL)
    }

    func stop() async -> MeetingResult {
        MeetingResult(state: .completed, durationSeconds: 1, segments: [], archiveContainsFrames: [.system: true])
    }

    func cancel() async -> MeetingResult {
        MeetingResult(state: .cancelled, durationSeconds: 1, segments: [], archiveContainsFrames: [.system: true])
    }

    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        MeetingResult(state: .partial, durationSeconds: 0, segments: [])
    }
}
