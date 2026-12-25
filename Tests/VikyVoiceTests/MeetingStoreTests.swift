import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Meeting store")
@MainActor
struct MeetingStoreTests {
    @Test("begins one directory with an active marker and reloads it")
    func directoryRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        #expect(
            FileManager.default.fileExists(atPath: store.directory(for: entry.id).appending(path: ".recording").path))
        let loaded = MeetingStore(rootURL: root)
        await loaded.load()
        #expect(loaded.entries.first?.id == entry.id)
        #expect(loaded.entries.first?.state == .partial)
    }

    @Test("partial replay preserves old text and completed replay replaces only requested source")
    func sourceSafeReplayAndRecoveryFlags() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-replay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        let oldSystem = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "old others")!
        let oldMic = MeetingTranscriptSegment(source: .microphone, startSeconds: 1, endSeconds: 2, text: "old you")!
        var persisted = entry
        persisted.segments = [oldSystem, oldMic]
        persisted.hasSystemAudio = true
        persisted.hasMicrophoneAudio = true
        persisted.hasRecoveryAudio = true
        try await store.persist(persisted)
        let systemURL = store.archiveURL(for: entry.id, source: .system)
        let micURL = store.archiveURL(for: entry.id, source: .microphone)
        try writeMeetingPlaybackCAF(to: systemURL)
        try writeMeetingPlaybackCAF(to: micURL)
        let partial = MeetingResult(
            state: .partial, durationSeconds: 1, segments: [],
            sourceFailures: [
                .system: EngineFailure(module: .stt, kind: .recoverable, code: "failed", message: "failed")
            ])
        try await store.replaceReplay(persisted, result: partial, sources: [.system])
        #expect(store.entries.first?.segments == [oldSystem, oldMic])
        #expect(FileManager.default.fileExists(atPath: systemURL.path))
        let newSystem = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "new others")!
        try writeMeetingPlaybackCAF(to: store.playbackURL(for: entry.id, source: .system))
        let complete = MeetingResult(state: .completed, durationSeconds: 1, segments: [newSystem])
        try await store.replaceReplay(persisted, result: complete, sources: [.system])
        #expect(store.entries.first?.segments == [newSystem, oldMic])
        #expect(store.entries.first?.primaryTranscriptionComplete == false)
        #expect(store.entries.first?.hasSystemAudio == true)
        #expect(store.entries.first?.hasMicrophoneAudio == true)
        #expect(store.entries.first?.hasRecoveryAudio == true)
        #expect(store.entries.first?.cleanupPending == false)
        #expect(FileManager.default.fileExists(atPath: systemURL.path))
        #expect(FileManager.default.fileExists(atPath: micURL.path))
    }

    @Test("a settled meeting keeps its recovery audio until it is explicitly released")
    func finishNoLongerDeletesArchives() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-finish-split-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .microphone))

        let settled = try await store.finish(
            entry,
            result: MeetingResult(
                state: .completed,
                durationSeconds: 1,
                segments: [],
                archiveContainsFrames: [.system: true, .microphone: true]))

        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .microphone).path))
        let released = try await store.releaseRecoveryAudio(settled)
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .microphone).path))
        #expect(released.hasRecoveryAudio == false)
        let releasedAgain = try await store.releaseRecoveryAudio(released)
        #expect(releasedAgain == released)
    }

    @Test("polished meetings keep their original segments and unpolished ones do not duplicate")
    func rawSegmentsAreStoredOnlyWhenThePolishChangedSomething() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-raw-segments-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let original = [
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 1, text: "we use figm"))
        ]
        let configuration = MeetingCleanupConfiguration(provider: .groq, model: "test-model")
        let changedEntry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var pendingChanged = changedEntry
        pendingChanged.primaryTranscriptionComplete = true
        pendingChanged.state = .completed
        pendingChanged.segments = original
        pendingChanged.enhancement = .pending
        try await store.persist(pendingChanged)
        let changedRunner = MeetingEnhancementRunner(
            progressSink: MeetingEnhancementProgressSink { _, _ in },
            cleanupConfiguration: configuration,
            polish: { segments, _, _, _ in
                guard let segment = segments.first else { return .empty }
                return MeetingTranscriptPolisher.Outcome(
                    replacements: [segment.id: "we use Figma"],
                    chunksTotal: 1,
                    chunksApplied: 1,
                    timedOut: false)
            })

        let polished = await changedRunner.run(
            entry: pendingChanged, store: store, speakers: speakers)

        #expect(polished.rawSegments == original)
        #expect(polished.segments.map(\.text) == ["we use Figma"])

        let unchangedEntry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var pendingUnchanged = unchangedEntry
        pendingUnchanged.primaryTranscriptionComplete = true
        pendingUnchanged.state = .completed
        pendingUnchanged.segments = original
        pendingUnchanged.enhancement = .pending
        try await store.persist(pendingUnchanged)
        let unchangedRunner = MeetingEnhancementRunner(
            progressSink: MeetingEnhancementProgressSink { _, _ in },
            cleanupConfiguration: configuration,
            polish: { _, _, _, _ in
                MeetingTranscriptPolisher.Outcome(
                    replacements: [:], chunksTotal: 1, chunksApplied: 0, timedOut: false)
            })

        let unpolished = await unchangedRunner.run(
            entry: pendingUnchanged, store: store, speakers: speakers)

        #expect(unpolished.rawSegments == nil)
        #expect(unpolished.segments == original)
    }

    @Test("a meeting waiting for the speaker models reloads as waiting")
    func awaitingModelsRoundTrips() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-awaiting-json-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        var waiting = try await store.finish(
            entry,
            result: MeetingResult(
                state: .completed, durationSeconds: 1, segments: [],
                labellingComplete: [.system: true, .microphone: false]))
        waiting.enhancement = .awaitingModels
        try await store.persist(waiting)

        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        let loaded = try #require(reloaded.entries.first)
        #expect(loaded.enhancement == .awaitingModels)
        #expect(loaded.labellingComplete == false)
    }

    @Test("a meeting written before live labelling decodes with no labelling state")
    func legacyEntryDecodes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-legacy-json-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let directory = root.appending(path: id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = """
            {"id":"\(id.uuidString)","startedAt":"2026-08-26T10:00:00Z","endedAt":"2026-08-26T10:30:00Z",
             "durationSeconds":1800,"state":"completed",
             "provider":{"provider":"localParakeet","model":"parakeet-tdt-0.6b-v3","modelLabel":"Parakeet TDT v3",
                         "processesAudioLocally":true},
             "segments":[{"id":"\(UUID().uuidString)","source":"system","startSeconds":0,"endSeconds":4,
                          "text":"hello","speakerID":"1"}],
             "hasSystemAudio":false,"hasMicrophoneAudio":false,"hasRecoveryAudio":false,
             "cleanupPending":false,"enhancement":"done"}
            """
        try Data(legacy.utf8).write(to: directory.appending(path: "meeting.json"))

        let store = MeetingStore(rootURL: root)
        await store.load()
        let loaded = try #require(store.entries.first)
        #expect(store.loadIssues.isEmpty)
        #expect(loaded.enhancement == .done)
        #expect(loaded.labellingComplete == nil)
        #expect(loaded.segments.first?.speakerID == "1")
    }

    @Test("partial system STT failure retains archive and prior transcript for Retry")
    func partialFailureRetainsRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-partial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        let old = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "old transcript")!
        var persisted = entry
        persisted.segments = [old]
        try await store.persist(persisted)
        let archive = store.archiveURL(for: entry.id, source: .system)
        try Data([1, 2, 3]).write(to: archive)
        let failure = EngineFailure(module: .stt, kind: .recoverable, code: "meeting-stt-failed", message: "STT failed")
        let result = MeetingResult(
            state: .partial, durationSeconds: 2, segments: [old], sourceFailures: [.system: failure],
            archiveContainsFrames: [.system: true])
        try await store.finish(persisted, result: result)
        #expect(store.entries.first?.segments == [old])
        #expect(store.entries.first?.hasRecoveryAudio == true)
        #expect(store.entries.first?.hasSystemAudio == true)
        #expect(store.entries.first?.cleanupPending == false)
        #expect(FileManager.default.fileExists(atPath: archive.path))
        #expect(
            FileManager.default.fileExists(atPath: store.directory(for: entry.id).appending(path: ".recording").path)
                == false)
    }

    @Test("zero-frame archive files are cleaned without recovery advertisement")
    func zeroFrameArchiveCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-zero-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        let systemURL = store.archiveURL(for: entry.id, source: .system)
        try Data([1]).write(to: systemURL)
        let settled = try await store.finish(
            entry,
            result: MeetingResult(
                state: .completed, durationSeconds: 1, segments: [], archiveContainsFrames: [.system: false]))
        _ = try await store.releaseRecoveryAudio(settled)
        #expect(!FileManager.default.fileExists(atPath: systemURL.path))
        #expect(store.entries.first?.hasSystemAudio == false)
        #expect(store.entries.first?.hasRecoveryAudio == false)
        #expect(store.entries.first?.cleanupPending == false)
    }

    @Test("cleanup reload resumes after a partial archive deletion boundary")
    func cleanupReloadAfterPartialDeletion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-cleanup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let disposer = FailOnSecondDisposer()
        let store = MeetingStore(rootURL: root, disposer: disposer)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .microphone))
        let result = MeetingResult(
            state: .completed, durationSeconds: 1, segments: [],
            archiveContainsFrames: [.system: true, .microphone: true])
        let settled = try await store.finish(entry, result: result)
        do {
            _ = try await store.releaseRecoveryAudio(settled)
            Issue.record("cleanup unexpectedly succeeded")
        } catch FailOnSecondDisposer.Error.failed {}
        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        #expect(reloaded.entries.first?.cleanupPending == false)
        #expect(reloaded.entries.first?.hasSystemAudio == false)
        #expect(reloaded.entries.first?.hasMicrophoneAudio == false)
        #expect(reloaded.entries.first?.hasRecoveryAudio == false)
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .microphone).path))
    }

    @Test("resumed cleanup removes a leftover recording marker across repeated reloads")
    func resumedCleanupRemovesMarkerIdempotently() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-marker-\(UUID().uuidString)")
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

        let first = MeetingStore(rootURL: root)
        await first.load()
        #expect(first.entries.first?.state == .completed)
        #expect(first.entries.first?.cleanupPending == false)
        #expect(
            !FileManager.default.fileExists(atPath: first.directory(for: entry.id).appending(path: ".recording").path))
        #expect(!FileManager.default.fileExists(atPath: first.archiveURL(for: entry.id, source: .system).path))
        #expect(FileManager.default.fileExists(atPath: first.playbackURL(for: entry.id, source: .system).path))

        let second = MeetingStore(rootURL: root)
        await second.load()
        #expect(second.entries.first?.state == .completed)
        #expect(second.entries.first?.cleanupPending == false)
        #expect(second.entries.first?.hasRecoveryAudio == false)
        #expect(second.playbackURLs(for: second.entries[0]).count == 1)
    }

    @Test("throwing deletion retains the entry and surfaces the disposer error")
    func throwingDeletion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-delete-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root, disposer: AlwaysThrowingDisposer())
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        do {
            try await store.delete(entry, toTrash: false)
            Issue.record("delete unexpectedly succeeded")
        } catch AlwaysThrowingDisposer.Error.failed {}
        #expect(store.entries.contains(where: { $0.id == entry.id }))
    }

    @Test("a write for a deleted meeting does not bring its folder back")
    func persistAfterDeleteIsRefused() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-delete-late-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try await store.delete(entry, toTrash: false)

        var late = entry
        late.state = .completed
        await #expect(throws: MeetingStoreError.deleted) { try await store.persist(late) }
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: entry.id).path))
        #expect(store.entries.isEmpty)
    }
}

private struct AlwaysThrowingDisposer: MeetingFileDisposing {
    enum Error: Swift.Error { case failed }
    func dispose(_ url: URL, toTrash: Bool) async throws { throw Error.failed }
}

private final class FailOnSecondDisposer: MeetingFileDisposing, @unchecked Sendable {
    enum Error: Swift.Error { case failed }
    private var count = 0
    func dispose(_ url: URL, toTrash: Bool) async throws {
        count += 1
        if count == 2 { throw Error.failed }
        try FileManager.default.removeItem(at: url)
    }
}
