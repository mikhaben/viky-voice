import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
private final class ControlledGeneration {
    private(set) var calls: [String] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    var parks = false
    var reply: Result<String, Error> = .success("Summary: fixed.")

    func generate(_ modelID: String) async throws -> String {
        calls.append(modelID)
        if parks {
            started?.resume()
            started = nil
            await withCheckedContinuation { gate = $0 }
        }
        return try reply.get()
    }

    func waitUntilStarted() async {
        guard gate == nil else { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
private final class InstallFlag {
    var installed: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ installed: Bool) { self.installed = installed }
    func install() {
        installed = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters.removeAll()
    }
    func wait() async { if !installed { await withCheckedContinuation { waiters.append($0) } } }
}

@Suite("Meeting summaries", .serialized, IsolatedSettings())
@MainActor
struct MeetingSummaryTests {
    private static let model = LocalTextModelCatalog.qwen3Instruct.id

    private func root() throws -> URL {
        TestDataRoot.activate()
        let url = TestDataRoot.url.appending(path: "meeting-summary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func settledMeeting(in store: MeetingStore, summaryModelID: String? = model) async throws -> MeetingEntry {
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .completed
        entry.enhancement = .done
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: false, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "unused",
            summaryModelID: summaryModelID)
        entry.segments = SyntheticMeeting.segments
        entry.rawSegments = SyntheticMeeting.segments
        try await store.persist(entry)
        try FileManager.default.removeItem(at: store.directory(for: entry.id).appending(path: ".recording"))
        return entry
    }

    private func runner(
        _ generation: ControlledGeneration, installed: InstallFlag = InstallFlag(true),
        names: @escaping @MainActor () -> [String: String] = { SyntheticMeeting.names }
    ) -> MeetingSummaryRunner {
        MeetingSummaryRunner(
            isInstalled: { _ in installed.installed },
            waitUntilInstalled: { _ in await installed.wait() },
            generate: { modelID, _, _ in try await generation.generate(modelID.model) },
            names: names)
    }

    private func record(_ store: MeetingStore, _ id: UUID) -> MeetingSummaryRecord? {
        if case .record(let record) = store.summaries[id] { return record }
        return nil
    }

    @Test("a meeting saved before summaries existed decodes with no summary model")
    func legacySnapshotDecodesWithoutSummary() throws {
        let json = #"{"speakerLabels":true,"cleanupEnabled":false,"cleanupProvider":"groq","cleanupModel":"m"}"#
        let snapshot = try JSONDecoder().decode(MeetingProcessingSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.summaryModelID == nil)
    }

    @Test("the summary model is captured at Start only when the opt-in is on")
    func startSnapshotCapturesOptIn() {
        let settings = SettingsScratch()
        settings.set(false, for: SettingsKeys.meetingSummaryEnabled)
        let off = MeetingProcessingSnapshot.current()
        settings.set(true, for: SettingsKeys.meetingSummaryEnabled)
        settings.set(Self.model, for: SettingsKeys.meetingSummaryModel)
        let on = MeetingProcessingSnapshot.current()
        settings.restore()
        #expect(off.summaryModelID == nil)
        #expect(on.summaryModelID == Self.model)
        #expect(SettingsDefaults.meetingSummaryEnabled == false)
    }

    @Test("a ready summary is saved beside the meeting, reloads, and leaves the transcript bytes unchanged")
    func readySummaryPersistsSeparately() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await settledMeeting(in: store)
        let meetingFile = store.directory(for: entry.id).appending(path: "meeting.json")
        let before = try Data(contentsOf: meetingFile)
        let generation = ControlledGeneration()
        generation.reply = .success("  Summary: Marco has not approved the €18,500 yet.  ")

        let outcome = await runner(generation).run(entry: entry, store: store)

        #expect(outcome == .published)
        #expect(try Data(contentsOf: meetingFile) == before)
        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        let saved = try #require(record(reloaded, entry.id))
        #expect(saved.modelID == Self.model)
        #expect(saved.sourceHash == MeetingSummarySource(segments: entry.segments, names: SyntheticMeeting.names).hash)
        guard case .ready(let text, _) = saved.phase else {
            Issue.record("not ready: \(saved.phase)")
            return
        }
        #expect(text == "Summary: Marco has not approved the €18,500 yet.")
        #expect(reloaded.entries.first?.segments == entry.segments)
        #expect(reloaded.entries.first?.rawSegments == entry.rawSegments)
    }

    @Test(
        "an empty, unreadable or truncated summary file never loads as ready",
        arguments: [
            #"{"modelID":"m","sourceHash":"h","phase":{"ready":{"text":"  ","generatedAt":"2026-11-07T00:00:00Z"}}}"#,
            #"{"modelID":"m","sourceHash":"","phase":{"pending":{}}}"#,
            #"{"modelID":"m","sourceHash":"h","phase":{"ready":{"te"#,
        ])
    func corruptRecordIsUnreadable(json: String) async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await settledMeeting(in: store)
        try Data(json.utf8).write(to: store.summaryURL(for: entry.id))
        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        #expect(reloaded.summaries[entry.id] == .unreadable)
        #expect(reloaded.entries.first?.segments == entry.segments)
    }

    @Test("empty output and model errors fail visibly, keeping the transcript; cancellation stays pending")
    func failuresAreNotSuccess() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await settledMeeting(in: store)
        let generation = ControlledGeneration()

        generation.reply = .success(" \n ")
        #expect(await runner(generation).run(entry: entry, store: store) == .published)
        #expect(
            record(store, entry.id)?.phase == .failed(message: MeetingSummaryError.emptySummary.localizedDescription))

        let limit = LocalTextError.promptTooLong(promptTokens: 9_000, outputTokens: 2_000, contextLimit: 8_192)
        generation.reply = .failure(limit)
        #expect(await runner(generation).run(entry: entry, store: store) == .published)
        #expect(record(store, entry.id)?.phase == .failed(message: limit.localizedDescription))

        generation.reply = .failure(CancellationError())
        #expect(await runner(generation).run(entry: entry, store: store) == .cancelled)
        #expect(record(store, entry.id)?.phase == .pending)
        #expect(store.entries.first?.segments == entry.segments)
    }

    @Test("work uses the model captured at Start, not a later settings change")
    func settingsChangeDoesNotRedirect() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await settledMeeting(in: store, summaryModelID: "captured-model")
        let settings = SettingsScratch()
        settings.set("other-model", for: SettingsKeys.meetingSummaryModel)
        settings.set(false, for: SettingsKeys.meetingSummaryEnabled)
        let generation = ControlledGeneration()
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner(generation))
        scheduler.enqueue(entry.id)
        settings.restore()
        await scheduler.waitForIdleForTesting()
        #expect(generation.calls == ["captured-model"])
        #expect(record(store, entry.id)?.modelID == "captured-model")
    }

    @Test("a legacy or opted-out meeting never acquires summary work")
    func legacyMeetingStaysUntouched() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await settledMeeting(in: store, summaryModelID: nil)
        let generation = ControlledGeneration()
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner(generation))
        scheduler.resumeAll()
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(generation.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.summaryURL(for: entry.id).path) == false)
    }

    @Test("an unsettled transcript is not summarized until its enhancement settles")
    func waitsForSettledTranscript() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await settledMeeting(in: store)
        entry.enhancement = .pending
        try await store.persist(entry)
        let generation = ControlledGeneration()
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner(generation))
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(generation.calls.isEmpty)
        entry.enhancement = .unsupported
        try await store.persist(entry)
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(generation.calls == [Self.model])
    }

    @Test("a missing model waits visibly, then resumes after install and again after relaunch")
    func missingModelWaitsAndResumes() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await settledMeeting(in: store)
        let generation = ControlledGeneration()
        let installed = InstallFlag(false)
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner(generation, installed: installed))
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(record(store, entry.id)?.phase == .awaitingModel)
        #expect(generation.calls.isEmpty)

        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()
        #expect(record(relaunched, entry.id)?.phase == .awaitingModel)

        installed.install()
        let settled = await waitForObserved(within: .seconds(10)) {
            if case .ready = self.record(store, entry.id)?.phase { return true }
            return false
        }
        #expect(settled)
        #expect(generation.calls == [Self.model])

        let resumedGeneration = ControlledGeneration()
        let resumed = MeetingSummaryScheduler(store: relaunched, runner: runner(resumedGeneration))
        resumed.resumeAll()
        await resumed.waitForIdleForTesting()
        #expect(resumedGeneration.calls == [Self.model])
    }

    @Test("a completion for changed speaker names is rejected and requires explicit regeneration")
    func staleCompletionIsRejected() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await settledMeeting(in: store)
        let names = SpeakerNamesBox()
        let generation = ControlledGeneration()
        generation.parks = true
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner(generation, names: { names.value }))
        scheduler.enqueue(entry.id)
        await generation.waitUntilStarted()
        let oldHash = MeetingSummarySource(segments: entry.segments, names: names.value).hash
        names.value["spk-marco"] = "Marco Rossi"
        let newHash = MeetingSummarySource(segments: entry.segments, names: names.value).hash
        generation.parks = false
        generation.release()
        await scheduler.waitForIdleForTesting()
        let saved = try #require(record(store, entry.id))
        #expect(saved.sourceHash == oldHash)
        #expect(generation.calls.count == 1)
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(generation.calls.count == 1)
        scheduler.retry(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(record(store, entry.id)?.sourceHash == newHash)
        #expect(generation.calls.count == 2)
        let display = MeetingSummaryDisplay.resolve(
            entry: entry,
            load: .record(
                MeetingSummaryRecord(
                    modelID: Self.model, sourceHash: oldHash, phase: .ready(text: "old", generatedAt: Date()))),
            currentSourceHash: newHash, isRunning: false, saveFailure: nil)
        #expect(display == .stale)
    }

    @Test("deleting a meeting during parked generation leaves no folder and no summary")
    func deletionDuringGenerationDoesNotResurrect() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root, disposer: PermanentDisposer())
        let entry = try await settledMeeting(in: store)
        let generation = ControlledGeneration()
        generation.parks = true
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner(generation))
        scheduler.enqueue(entry.id)
        await generation.waitUntilStarted()
        try await store.delete(entry)
        generation.release()
        await scheduler.waitForIdleForTesting()
        #expect(FileManager.default.fileExists(atPath: store.directory(for: entry.id).path) == false)
        #expect(store.summaries[entry.id] == nil)
        await #expect(throws: MeetingStoreError.deleted) {
            try await store.writeSummary(
                MeetingSummaryRecord(modelID: Self.model, sourceHash: "h", phase: .pending), for: entry.id)
        }
    }

    @Test(
        "a summary save that fails shows a failure with Retry, not queued work, and the transcript stays",
        arguments: [1, 2])
    func failedSummarySaveIsVisibleAndRetryable(failingWrite: Int) async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = SummaryWriteFailure(failingWrite: failingWrite)
        let store = MeetingStore(rootURL: root, writer: writer)
        let entry = try await settledMeeting(in: store)
        let meetingFile = store.directory(for: entry.id).appending(path: "meeting.json")
        let before = try Data(contentsOf: meetingFile)
        let generation = ControlledGeneration()
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner(generation))

        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()

        #expect(generation.calls.count == failingWrite - 1)
        let failure = try #require(scheduler.saveFailures[entry.id])
        #expect(failure.contains("disk full"))
        let display = MeetingSummaryDisplay.resolve(
            entry: entry, load: store.summaries[entry.id],
            currentSourceHash: scheduler.currentSource(for: entry).hash, isRunning: false,
            saveFailure: scheduler.saveFailures[entry.id])
        #expect(display == .failed(message: "The summary could not be saved: \(failure)"))
        #expect(display?.allowsRetry == true)
        #expect(try Data(contentsOf: meetingFile) == before)

        scheduler.retry(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(scheduler.saveFailures[entry.id] == nil)
        guard case .ready = record(store, entry.id)?.phase else {
            Issue.record("retry did not publish")
            return
        }
    }

    @Test("unfinished meeting from before quit finishes cleanup and summary at launch")
    func unfinishedMeetingFinishesAtLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-relaunch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let seedStore = MeetingStore(rootURL: root)
        let processing = MeetingProcessingSnapshot(
            speakerLabels: false,
            cleanupEnabled: true,
            cleanupProvider: .groq,
            cleanupModel: "llama-3.3-70b-versatile",
            summaryModelID: "test-summary",
            summaryProviderID: TransformProviderKind.groq.rawValue)
        let entry = try await seedStore.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            processing: processing)
        let segment = try #require(
            MeetingTranscriptSegment(
                source: .microphone, startSeconds: 0, endSeconds: 4, text: "Raw meeting line"))
        var finishedAtQuit = try await seedStore.finish(
            entry,
            result: MeetingResult(state: .completed, durationSeconds: 4, segments: [segment]),
            derivesPlayback: false)
        finishedAtQuit.enhancement = .pending
        try await seedStore.persist(finishedAtQuit)

        let relaunchStore = MeetingStore(rootURL: root)
        let appState = AppState()
        let cleanupRan = Mutex(false)
        let summaryRan = Mutex(false)
        let coordinator = MeetingCoordinator(
            appState: appState,
            store: relaunchStore,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting,
            makeEnhancementRunner: { sink in
                MeetingEnhancementRunner(
                    progressSink: sink,
                    passes: .inertForTesting,
                    polish: { segments, _, _, _ in
                        cleanupRan.withLock { $0 = true }
                        let firstID = segments.first?.id
                        let replacements = firstID.map { [$0: "Polished meeting line"] } ?? [:]
                        return MeetingTranscriptPolisher.Outcome(
                            replacements: replacements, chunksTotal: 1, chunksApplied: 1, timedOut: false)
                    })
            },
            makeSession: { _, _, _ in ScriptedMeetingSession() },
            resolveLabelling: { _ in nil },
            summaryRunner: MeetingSummaryRunner(
                isInstalled: { _ in true },
                waitUntilInstalled: { _ in },
                generate: { _, _, _ in
                    summaryRan.withLock { $0 = true }
                    return "Summary: Meeting finished."
                },
                names: { [:] }))

        await coordinator.load()
        await coordinator.waitForEnhancementsForTesting()
        await coordinator.summaries.waitForIdleForTesting()

        #expect(cleanupRan.withLock { $0 })
        #expect(summaryRan.withLock { $0 })
        #expect(relaunchStore.entries.first?.segments.first?.text == "Polished meeting line")
        if case .record(let summary) = relaunchStore.summaries[entry.id],
            case .ready(let text, _) = summary.phase
        {
            #expect(text == "Summary: Meeting finished.")
        } else {
            Issue.record("expected summary to finish at launch")
        }
    }
}

private final class SummaryWriteFailure: MeetingFileWriting {
    private let state: Mutex<Int>
    private let failingWrite: Int

    init(failingWrite: Int) {
        self.failingWrite = failingWrite
        state = Mutex(0)
    }

    func write(_ data: Data, to url: URL) async throws {
        if url.lastPathComponent == "summary.json" {
            let count = state.withLock { count in
                count += 1
                return count
            }
            if count == failingWrite {
                throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSLocalizedDescriptionKey: "disk full"])
            }
        }
        try await AtomicMeetingFileWriter().write(data, to: url)
    }
}

@MainActor
private final class SpeakerNamesBox {
    var value = SyntheticMeeting.names
}

private struct PermanentDisposer: MeetingFileDisposing {
    func dispose(_ url: URL, toTrash: Bool) async throws {
        try FileManager.default.removeItem(at: url)
    }
}
