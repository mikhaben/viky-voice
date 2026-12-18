import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting corrections", IsolatedSettings())
struct MeetingCorrectionsTests {
    @Test(
        "offline labels cannot erase an unarchived tail, a boundary-straddling row, or another lane",
        arguments: [false, true])
    func offlineArchiveCutoff(empty: Bool) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .partial
        entry.enhancement = .pending
        entry.hasSystemAudio = true
        entry.hasRecoveryAudio = true
        entry.segments = try originalSegments()
        try await store.persist(entry)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system), frames: 160_000)
        let replacement = try segment(.system, 0, 4, "archive prefix")
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true },
            label: { _, _, _ in MeetingEnhancementResult(segments: empty ? [] : [replacement]) },
            repairSeams: { segments, _, _, _ in segments })
        let runner = MeetingEnhancementRunner(progressSink: MeetingEnhancementProgressSink { _, _ in }, passes: passes)

        let saved = await runner.run(
            entry: entry, store: store, speakers: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")))

        #expect(saved.enhancement == .unsupported)
        #expect(saved.labellingComplete != true)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        #expect(
            saved.segments.map(\.text)
                == (empty
                    ? ["old prefix", "other lane", "straddling boundary", "later live tail"]
                    : ["archive prefix", "other lane", "straddling boundary", "later live tail"]))
    }

    @Test("replay cannot erase text beyond the CAF cutoff or on an unavailable lane", arguments: [false, true])
    func replayArchiveCutoff(empty: Bool) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .partial
        entry.hasSystemAudio = true
        entry.hasRecoveryAudio = true
        entry.segments = try originalSegments()
        try await store.persist(entry)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system), frames: 160_000)
        let replacement = try segment(.system, 0, 4, "archive prefix")

        try await store.replaceReplay(
            entry,
            result: MeetingResult(
                state: .completed, durationSeconds: 10, segments: empty ? [] : [replacement]), sources: [.system])

        #expect(
            store.entries.first?.segments.map(\.text)
                == (empty
                    ? ["old prefix", "other lane", "straddling boundary", "later live tail"]
                    : ["archive prefix", "other lane", "straddling boundary", "later live tail"]))
    }

    @Test("a coarse replacement crossing a preserved boundary cannot silently drop the preceding words")
    func crossingReplacementDeclinesDestructiveMerge() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.segments = try [
            segment(.system, 0, 8, "prefix ending before cutoff"), segment(.system, 8, 12, "straddling boundary"),
        ]
        try await store.persist(entry)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system), frames: 160_000)
        let replacement = try segment(.system, 0, 10, "coarse archive turn overlapping preserved text")
        do {
            try await store.replaceReplay(
                entry, result: MeetingResult(state: .completed, durationSeconds: 10, segments: [replacement]),
                sources: [.system])
            Issue.record("a coarse replacement was dropped along with its original prefix")
        } catch {
            #expect(error.localizedDescription.contains("original transcript was kept"))
        }
        #expect(store.entries.first?.segments == entry.segments)
        #expect(store.entries.first?.displayedErrorMessage?.contains("original transcript was kept") == true)
    }

    @Test("unverifiable archive coverage visibly declines replay and offline replacement")
    func unverifiableCoveragePreservesText() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .partial
        entry.enhancement = .pending
        entry.hasSystemAudio = true
        entry.hasRecoveryAudio = true
        entry.segments = try originalSegments()
        try await store.persist(entry)
        try Data([1, 2, 3]).write(to: store.archiveURL(for: entry.id, source: .system))
        let replacement = try segment(.system, 0, 4, "unsafe replacement")
        do {
            try await store.replaceReplay(
                entry, result: MeetingResult(state: .completed, durationSeconds: 4, segments: [replacement]),
                sources: [.system])
            Issue.record("replay accepted unknown coverage")
        } catch {
            #expect(error.localizedDescription.contains("original transcript was kept"))
        }
        #expect(store.entries.first?.segments == entry.segments)
        #expect(store.entries.first?.displayedErrorMessage?.contains("original transcript was kept") == true)
        entry.primaryTranscriptionComplete = true
        try await store.persist(entry)
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true },
            label: { _, _, _ in MeetingEnhancementResult(segments: [replacement]) },
            repairSeams: { segments, _, _, _ in segments })
        let runner = MeetingEnhancementRunner(progressSink: MeetingEnhancementProgressSink { _, _ in }, passes: passes)
        let saved = await runner.run(
            entry: entry, store: store, speakers: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")))
        #expect(saved.enhancement == .failed)
        #expect(saved.enhancementErrorMessage?.contains("original transcript was kept") == true)
        #expect(saved.segments == entry.segments)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
    }

    @Test(
        "revocation during an offline pass cannot resurrect captured names or embeddings",
        arguments: ["forget", "off", "off-on"])
    func forgetDuringOfflinePass(revocation: String) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        if revocation == "forget" {
            try await speakers.reinforce([oldVoice], observation: speakers.beginObservation())
        }
        let gate = CorrectionGate()
        var entry = try await store.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            processing: MeetingStartConfiguration.current(speakerMemory: true).processing)
        entry.state = .partial
        entry.enhancement = .pending
        entry.hasSystemAudio = true
        entry.hasRecoveryAudio = true
        try await store.persist(entry)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        let voice = oldVoice
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true },
            label: { _, _, _ in
                await gate.enterAndWait()
                return MeetingEnhancementResult(segments: [], speakers: [voice])
            },
            repairSeams: { segments, _, _, _ in segments })
        let runner = MeetingEnhancementRunner(progressSink: MeetingEnhancementProgressSink { _, _ in }, passes: passes)
        let pending = entry
        let task = Task { await runner.run(entry: pending, store: store, speakers: speakers) }
        await gate.waitUntilEntered()
        try await revoke(speakers, action: revocation)
        await gate.release()
        _ = await task.value

        let reloaded = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        try await reloaded.load()
        #expect(reloaded.speakers.isEmpty)
        speakers.setMemoryEnabled(true)
        try await speakers.reinforce(
            [MeetingSpeakerProfile(id: "new-voice", embedding: [1, 0])], observation: speakers.beginObservation())
        let renewed = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        try await renewed.load()
        #expect(renewed.known().map(\.id) == ["new-voice"])
    }

    @Test(
        "revocation while live capture holds recalled profiles prevents stale enrollment at settlement",
        arguments: ["forget", "off", "off-on"])
    func forgetDuringLiveMeeting(revocation: String) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        if revocation == "forget" {
            try await speakers.reinforce([oldVoice], observation: speakers.beginObservation())
        }
        let session = CorrectionSession(
            result: MeetingResult(state: .completed, durationSeconds: 1, segments: [], speakers: [oldVoice]))
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: MeetingStore(rootURL: root), speakerStore: speakers
        ) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        try await revoke(speakers, action: revocation)
        await coordinator.stop()

        let reloaded = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        try await reloaded.load()
        #expect(reloaded.speakers.isEmpty)
    }

    @Test("no-pass echo dedup publishes the same final rows and Copy as persisted text")
    func noPassFinalTextMatchesLiveCopy() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var originals: [MeetingTranscriptSegment] = []
        for index in 0..<4 {
            let start = Double(index * 4)
            let text = "These are the shared meeting words number \(index)"
            originals += try [segment(.system, start, start + 3, text), segment(.microphone, start, start + 3, text)]
        }
        let store = MeetingStore(rootURL: root)
        let session = CorrectionSession(
            result: MeetingResult(state: .completed, durationSeconds: 16, segments: originals))
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        await coordinator.startWithConsentForTesting(speakerLabels: false)
        for segment in originals { coordinator.handleForTesting(.transcriptSegment(segment)) }
        coordinator.handleForTesting(.transcriptPreview(.system, text: "unfinished preview"))
        await coordinator.stop()

        let saved = try #require(store.entries.first)
        #expect(saved.processing?.speakerLabels == true)
        #expect(saved.processing?.cleanupEnabled == false)
        #expect(saved.enhancement == .unsupported)
        #expect(saved.segments.count == 4)
        #expect(saved.segments.allSatisfy { $0.source == .system })
        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        #expect(reloaded.entries.first?.segments == saved.segments)
        #expect(coordinator.liveTranscript.rows.map(\.text) == saved.segments.map(\.text))
        #expect(
            MeetingTranscriptFormatter.markdown(MeetingUIProjection.segments(fromRows: coordinator.liveTranscript.rows))
                == MeetingTranscriptFormatter.markdown(saved.segments))
    }

    @Test("Start waits for participant consent before lease, model preparation, storage or capture")
    func unconfirmedStartHasNoSideEffects() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        var preparations = 0
        let calls = CorrectionCalls()
        let coordinator = MeetingCoordinator(
            appState: appState, store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting,
            makeSession: { _, _, _ in
                calls.increment()
                return CorrectionSession(result: MeetingResult(state: .completed, durationSeconds: 0, segments: []))
            },
            resolveLabelling: { _ in
                preparations += 1
                return nil
            })

        coordinator.start()

        #expect(preparations == 0)
        #expect(calls.count == 0)
        #expect(appState.isMeetingCaptureLeased == false)
        #expect(store.entries.isEmpty)
        #expect(coordinator.pendingStart != nil)
        coordinator.cancelStart()
        #expect(coordinator.confirmStart() == nil)
        #expect(coordinator.canStartMeeting)
    }

    private func revoke(_ speakers: MeetingSpeakerStore, action: String) async throws {
        if action == "forget" {
            try await speakers.forgetAll()
        } else {
            speakers.setMemoryEnabled(false)
            if action == "off-on" { speakers.setMemoryEnabled(true) }
        }
    }

    private var oldVoice: MeetingSpeakerProfile {
        MeetingSpeakerProfile(id: "old-voice", name: "Forgotten name", embedding: [0.6, 0.8])
    }

    private func originalSegments() throws -> [MeetingTranscriptSegment] {
        try [
            segment(.system, 0, 4, "old prefix"), segment(.microphone, 5, 6, "other lane"),
            segment(.system, 9, 12, "straddling boundary"), segment(.system, 12, 20, "later live tail"),
        ]
    }

    private func segment(_ source: MeetingAudioSource, _ start: Double, _ end: Double, _ text: String) throws
        -> MeetingTranscriptSegment
    {
        try #require(MeetingTranscriptSegment(source: source, startSeconds: start, endSeconds: end, text: text))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "meeting-corrections-\(UUID().uuidString)")
    }
}

private actor CorrectionSession: MeetingSessionProtocol {
    let result: MeetingResult
    init(result: MeetingResult) { self.result = result }
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult { result }
    func cancel() async -> MeetingResult { result }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult { result }
}

private actor CorrectionGate {
    private var entered = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }
    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiter = $0 }
    }
    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private final class CorrectionCalls: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func increment() { value.withLock { $0 += 1 } }
}
