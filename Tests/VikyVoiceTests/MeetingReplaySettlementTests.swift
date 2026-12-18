import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

private actor ReplayedWordsSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult { .init(state: .completed, durationSeconds: 0, segments: []) }
    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        let segment = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "replayed words")!
        return MeetingResult(state: .completed, durationSeconds: 1, segments: [segment])
    }
}

@MainActor
private final class ArchiveReadingSpeakerPass: MeetingEnhancementRunning {
    private(set) var archivePresentAtPass: [Bool] = []

    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry {
        archivePresentAtPass.append(
            FileManager.default.fileExists(
                atPath: store.archiveURL(for: entry.id, source: .system).path))
        var labelled = entry
        labelled.segments = entry.segments.compactMap {
            MeetingTranscriptSegment(
                id: $0.id, source: $0.source, startSeconds: $0.startSeconds, endSeconds: $0.endSeconds,
                text: $0.text, speakerID: "spk-a")
        }
        labelled.enhancement = .done
        labelled.labellingComplete = true
        do {
            try await store.persist(labelled)
            return try await store.releaseRecoveryAudio(labelled, includingPartial: true)
        } catch {
            Issue.record("speaker pass could not save: \(error)")
            return labelled
        }
    }
}

private final class RecordedSpeakerPass: Sendable {
    private let archive: URL
    private let state = Mutex<(installed: Bool, calls: [String], archivePresentAtLabel: [Bool])>((false, [], []))

    init(archive: URL) { self.archive = archive }

    var calls: [String] { state.withLock { $0.calls } }
    var archivePresentAtLabel: [Bool] { state.withLock { $0.archivePresentAtLabel } }
    func installDiarizer() { state.withLock { $0.installed = true } }

    var passes: MeetingSpeakerPasses {
        MeetingSpeakerPasses(
            diarizerInstalled: { [self] in
                state.withLock {
                    $0.calls.append("diarizerInstalled")
                    return $0.installed
                }
            },
            label: { [self] request, _, _ in
                let present =
                    request.archives[.system] == archive && FileManager.default.fileExists(atPath: archive.path)
                state.withLock {
                    $0.calls.append("label")
                    $0.archivePresentAtLabel.append(present)
                }
                return MeetingEnhancementResult(segments: [
                    MeetingTranscriptSegment(
                        source: .system, startSeconds: 0, endSeconds: 1, text: "replayed words",
                        speakerID: "spk-offline")!
                ])
            },
            repairSeams: { [self] segments, _, _, _ in
                state.withLock { $0.calls.append("repairSeams") }
                return segments
            })
    }
}

@MainActor
@Suite("Replay settles through the captured processing", .serialized, .timeLimit(.minutes(1)))
struct MeetingReplaySettlementTests {
    private static let model = LocalTextModelCatalog.qwen3Instruct.id

    @Test(
        "a failed, textless meeting replays, keeps its CAF for the captured speaker pass, then summarizes",
        arguments: [MeetingEnhancementState.failed, nil])
    func replayRunsTheCapturedPassThenTheSummary(previous: MeetingEnhancementState?) async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "meeting-replay-settle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let meetings = root.appending(path: "Meetings")
        let crashed = try await MeetingStore(rootURL: meetings).begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        let store = MeetingStore(rootURL: meetings)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: crashed.id, source: .system))
        await store.load()
        var failed = try #require(store.entries.first)
        failed.state = .failed
        failed.enhancement = previous
        failed.enhancementErrorMessage = previous == nil ? nil : "provider outage"
        failed.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "unused",
            summaryModelID: Self.model)
        try await store.persist(failed)
        #expect(failed.segments.isEmpty)
        #expect(failed.hasSystemAudio)

        let pass = ArchiveReadingSpeakerPass()
        var summarized: [String] = []
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let coordinator = MeetingCoordinator(
            appState: AppState(store: fixture.store), store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting,
            makeEnhancementRunner: { _ in pass },
            makeSession: { _, _, _ in ReplayedWordsSession() },
            resolveLabelling: { _ in nil },
            summaryRunner: MeetingSummaryRunner(
                isInstalled: { _ in true }, waitUntilInstalled: { _ in },
                generate: { _, _, user in
                    summarized.append(user)
                    return "Summary: replayed words."
                },
                names: { ["spk-a": "Ana"] }))

        await coordinator.retry(failed)
        await coordinator.waitForEnhancementsForTesting()
        await coordinator.summaries.waitForIdleForTesting()

        let settled = try #require(store.entries.first)
        #expect(pass.archivePresentAtPass == [true])
        #expect(settled.state == .completed)
        #expect(settled.enhancement == .done)
        #expect(settled.segments.map(\.text) == ["replayed words"])
        #expect(settled.segments.map(\.speakerID) == ["spk-a"])
        #expect(
            FileManager.default.fileExists(atPath: store.archiveURL(for: settled.id, source: .system).path) == false)
        #expect(summarized.count == 1)
        #expect(summarized.first?.contains("Ana") == true)
        guard case .record(let record) = store.summaries[settled.id], case .ready = record.phase else {
            Issue.record("no ready summary: \(String(describing: store.summaries[settled.id]))")
            return
        }
        #expect(record.sourceHash == MeetingSummarySource(segments: settled.segments, names: ["spk-a": "Ana"]).hash)
    }

    @Test("replaying a live-labelled partial meeting makes the real runner label offline, not only repair seams")
    func replayOfLiveLabelledRecoveryLabelsOfflineBeforeReleasingTheArchive() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "meeting-replay-relabel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let meetings = root.appending(path: "Meetings")
        let crashed = try await MeetingStore(rootURL: meetings).begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        let store = MeetingStore(rootURL: meetings)
        let archive = store.archiveURL(for: crashed.id, source: .system)
        try writeMeetingPlaybackCAF(to: archive)
        await store.load()
        var labelled = try #require(store.entries.first)
        labelled.state = .partial
        labelled.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 1, text: "live words", speakerID: "spk-live")),
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 5, endSeconds: 6, text: "tail words", speakerID: "spk-tail")),
        ]
        labelled.labellingComplete = true
        labelled.enhancement = .done
        labelled.hasSystemAudio = true
        labelled.hasRecoveryAudio = true
        labelled.playbackPendingSources = [.system]
        labelled.playbackErrorMessage = "The playback copy could not be saved."
        labelled.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "unused",
            summaryModelID: Self.model)
        try await store.persist(labelled)

        let pass = RecordedSpeakerPass(archive: archive)
        var summarized: [String] = []
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let coordinator = MeetingCoordinator(
            appState: AppState(store: fixture.store), store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"), memoryEnabled: false),
            speakerPasses: pass.passes,
            makeSession: { _, _, _ in ReplayedWordsSession() },
            resolveLabelling: { _ in nil },
            summaryRunner: MeetingSummaryRunner(
                isInstalled: { _ in true }, waitUntilInstalled: { _ in },
                generate: { _, _, user in
                    summarized.append(user)
                    return "Summary."
                },
                names: { [:] }))

        await coordinator.retry(labelled)
        await coordinator.waitForEnhancementsForTesting()
        await coordinator.summaries.waitForIdleForTesting()

        let waiting = try #require(store.entries.first)
        #expect(waiting.labellingComplete == false)
        #expect(waiting.primaryTranscriptionComplete == false)
        #expect(waiting.enhancement == .unsupported)
        #expect(pass.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: archive.path))
        #expect(waiting.segments.map(\.text) == ["replayed words", "tail words"])
        #expect(waiting.segments.map(\.speakerID) == [nil, "spk-tail"])
        #expect(summarized.isEmpty)

        pass.installDiarizer()
        await coordinator.runAwaitingPasses()
        await coordinator.waitForEnhancementsForTesting()
        await coordinator.summaries.waitForIdleForTesting()

        let retained = try #require(store.entries.first)
        #expect(pass.calls == ["diarizerInstalled"])
        #expect(retained.primaryTranscriptionComplete == false)
        #expect(retained.enhancement == .unsupported)
        #expect(retained.segments == waiting.segments)
        #expect(FileManager.default.fileExists(atPath: archive.path))
        #expect(summarized.isEmpty)
    }

    @Test("a replay whose captured processing asks for no pass releases the CAF and still summarizes")
    func replayWithoutAPassSettlesUnsupported() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "meeting-replay-nopass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let meetings = root.appending(path: "Meetings")
        let crashed = try await MeetingStore(rootURL: meetings).begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        let store = MeetingStore(rootURL: meetings)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: crashed.id, source: .system))
        await store.load()
        var failed = try #require(store.entries.first)
        failed.processing = MeetingProcessingSnapshot(
            speakerLabels: false, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "unused",
            summaryModelID: Self.model)
        try await store.persist(failed)

        let pass = ArchiveReadingSpeakerPass()
        var summarized = 0
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let coordinator = MeetingCoordinator(
            appState: AppState(store: fixture.store), store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting,
            makeEnhancementRunner: { _ in pass },
            makeSession: { _, _, _ in ReplayedWordsSession() },
            resolveLabelling: { _ in nil },
            summaryRunner: MeetingSummaryRunner(
                isInstalled: { _ in true }, waitUntilInstalled: { _ in },
                generate: { _, _, _ in
                    summarized += 1
                    return "Summary."
                },
                names: { [:] }))

        await coordinator.retry(failed)
        await coordinator.waitForEnhancementsForTesting()
        await coordinator.summaries.waitForIdleForTesting()

        let settled = try #require(store.entries.first)
        #expect(pass.archivePresentAtPass.isEmpty)
        #expect(settled.state == .completed)
        #expect(settled.enhancement == .unsupported)
        #expect(
            FileManager.default.fileExists(atPath: store.archiveURL(for: settled.id, source: .system).path) == false)
        #expect(summarized == 1)
    }
}
