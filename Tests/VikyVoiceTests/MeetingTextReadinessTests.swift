import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MeetingTextReadinessTests {
    private func fixture() async throws -> (URL, MeetingStore, MeetingEntry) {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "text-contract-\(UUID().uuidString)")
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: true,
            cleanupProvider: .groq, cleanupModel: "captured-cleanup", summaryModelID: "operator/custom-summary",
            summaryProviderID: TransformProviderKind.openai.rawValue, summaryKeychainAccount: "captured-account")
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        let segment = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 0, endSeconds: 1, text: "Send the invoice tomorrow."))
        entry = try await store.finish(
            entry,
            result: MeetingResult(
                state: .completed, durationSeconds: 1,
                segments: [segment], archiveContainsFrames: [.system: true]))
        entry.enhancement = .pending
        try await store.persist(entry)
        return (root, store, entry)
    }

    private func polish(_ applied: Int = 1, total: Int = 1) -> MeetingTranscriptPolisher.Outcome {
        .init(replacements: [:], chunksTotal: total, chunksApplied: applied, timedOut: false)
    }

    @Test func cleanupFailureRequiresExplicitRetryAndNeverPublishesPartialChunks() async throws {
        let (root, store, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Mutex(0)
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let runner = MeetingEnhancementRunner(
            progressSink: .init { _, _ in }, passes: .inertForTesting,
            polish: { segments, _, _, _ in
                let attempt = calls.withLock {
                    $0 += 1
                    return $0
                }
                return .init(
                    replacements: [segments[0].id: "Partial changed text"], chunksTotal: 2,
                    chunksApplied: attempt == 1 ? 1 : 2, timedOut: false)
            })
        let failed = await runner.run(entry: entry, store: store, speakers: speakers)
        #expect(failed.segments == entry.segments)
        #expect(failed.cleanupError != nil)
        #expect(!MeetingSummaryScheduler.transcriptSettled(failed))
        _ = await runner.run(entry: failed, store: store, speakers: speakers)
        #expect(calls.withLock { $0 } == 1)
        let fixtureStore = IsolatedStore()
        defer { fixtureStore.removeFiles() }
        let coordinator = MeetingCoordinator(
            appState: AppState(store: fixtureStore.store), store: store,
            speakerStore: speakers, makeEnhancementRunner: { _ in runner },
            summaryRunner: MeetingSummaryRunner(
                isInstalled: { _ in true }, waitUntilInstalled: { _ in },
                generate: { _, _, _ in "Recovered summary" }, names: { [:] }))
        await coordinator.retryCleanup(failed)
        await coordinator.waitForEnhancementsForTesting()
        let recovered = try #require(store.entries.first)
        #expect(calls.withLock { $0 } == 2)
        #expect(recovered.cleanupSatisfied)
        #expect(recovered.segments[0].text == "Partial changed text")
        #expect(recovered.enhancement == .awaitingModels)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        coordinator.summaries.cancelAll()
    }

    @Test func laterLabelTextIsStaleWithoutAutomaticCloudRegeneration() async throws {
        let (root, store, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let cleanups = Mutex(0)
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let clean: MeetingEnhancementRunner.PolishOperation = { _, provider, model, _ in
            #expect(provider == .groq)
            #expect(model == "captured-cleanup")
            cleanups.withLock { $0 += 1 }
            return .init(replacements: [:], chunksTotal: 1, chunksApplied: 1, timedOut: false)
        }
        let waitingRunner = MeetingEnhancementRunner(
            progressSink: .init { _, _ in }, passes: .inertForTesting, polish: clean)
        var waiting = await waitingRunner.run(entry: entry, store: store, speakers: speakers)
        var routes: [MeetingSummaryRoute] = []
        let names = Mutex<[String: String]>([:])
        let scheduler = MeetingSummaryScheduler(
            store: store,
            runner: MeetingSummaryRunner(
                isInstalled: { _ in
                    Issue.record("Cloud must not inspect local installation")
                    return false
                }, waitUntilInstalled: { _ in },
                generate: { route, system, user in
                    routes.append(route)
                    #expect(system == MeetingSummaryPrompt.system)
                    #expect(user.contains("invoice"))
                    return "Invoice due tomorrow."
                }, names: { names.withLock { $0 } }))
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(routes.count == 1)
        #expect(waiting.enhancement == .awaitingModels)
        #expect(cleanups.withLock { $0 } == 1)
        waiting.enhancement = .pending
        try await store.persist(waiting)
        let labelled = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 0, endSeconds: 1,
                text: "Please send the invoice tomorrow.", speakerID: "spk-a"))
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true },
            label: { _, _, _ in MeetingEnhancementResult(segments: [labelled]) },
            repairSeams: { segments, _, _, _ in segments })
        let saved = await MeetingEnhancementRunner(progressSink: .init { _, _ in }, passes: passes, polish: clean)
            .run(entry: waiting, store: store, speakers: speakers)
        #expect(saved.enhancement == .done)
        #expect(saved.labellingComplete == true)
        #expect(cleanups.withLock { $0 } == 2)
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(routes.count == 1)
        #expect(
            MeetingSummaryDisplay.resolve(
                entry: saved, load: store.summaries[entry.id],
                currentSourceHash: scheduler.currentSource(for: saved).hash, isRunning: false, saveFailure: nil)
                == .stale)
        names.withLock { $0["spk-a"] = "Ana" }
        _ = await waitingRunner.run(entry: saved, store: store, speakers: speakers)
        #expect(cleanups.withLock { $0 } == 2)
        scheduler.retry(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(routes.count == 2)
        #expect(
            routes.allSatisfy {
                $0.provider == .openai && $0.model == "operator/custom-summary"
                    && $0.keychainAccount == "captured-account"
            })
        if case .record(let record) = store.summaries[entry.id] {
            #expect(record.summaryProvider == .openai)
        } else {
            Issue.record("Missing cloud provenance")
        }
        scheduler.cancelAll()
    }

    @Test func cloudFailuresAndUnknownProvidersNeverWaitForLocalModels() async throws {
        let (root, store, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var ready = entry
        ready.cleanupResolution = .succeeded(sourceHash: MeetingTextFingerprint.hash(entry.segments))
        try await store.persist(ready)
        let runner = MeetingSummaryRunner(
            isInstalled: { _ in
                Issue.record("Cloud installation check")
                return false
            },
            waitUntilInstalled: { _ in }, generate: { _, _, _ in throw LLMError.missingAPIKey(provider: "OpenAI") },
            names: { [:] })
        #expect(await runner.run(entry: ready, store: store) == .published)
        guard case .record(let failure) = store.summaries[entry.id] else {
            Issue.record("Missing failure")
            return
        }
        if case .failed(let message) = failure.phase {
            #expect(message.contains("OpenAI"))
        } else {
            Issue.record("Cloud failure incorrectly awaited a local model")
        }
        ready.processing?.summaryProviderID = "unsupported-provider"
        try await store.persist(ready)
        #expect(await runner.run(entry: ready, store: store) == .published)
        guard case .record(let unsupported) = store.summaries[entry.id] else {
            Issue.record("Missing unsupported result")
            return
        }
        if case .failed(let message) = unsupported.phase {
            #expect(message == MeetingStatusText.summaryProviderUnsupported.rawValue)
        } else {
            Issue.record("Unknown route did not fail")
        }
    }

    @Test func partialAndFailedReplayNeverAdmitRetainedOldText() async throws {
        let (root, store, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let partial = try await store.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 1,
                segments: entry.segments,
                sourceFailures: [
                    .system: EngineFailure(
                        module: .audioInput, kind: .recoverable,
                        code: "archive-failed", message: "Archive failure can mask a preceding STT failure")
                ], archiveContainsFrames: [.system: true]))
        #expect(partial.primaryTranscriptionComplete == false)
        #expect(!MeetingSummaryScheduler.transcriptSettled(partial))
        #expect(partial.hasRecoveryAudio)
        var inflight = entry
        inflight.primaryTranscriptionComplete = false
        inflight.enhancement = .done
        inflight.cleanupResolution = .succeeded(sourceHash: MeetingTextFingerprint.hash(inflight.segments))
        #expect(!MeetingSummaryScheduler.transcriptSettled(inflight))
        inflight.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 2, text: "Straddles retained audio"))
        ]
        try await store.persist(inflight)
        do {
            try await store.replaceReplay(
                inflight,
                result: MeetingResult(
                    state: .completed, durationSeconds: 1,
                    segments: entry.segments), sources: [.system])
            Issue.record("Straddling replay must preserve the original rather than claim completion")
        } catch {
            #expect(error.localizedDescription.contains("original transcript was kept"))
        }
        #expect(store.entries.first?.primaryTranscriptionComplete == false)
        #expect(store.entries.first?.state == .partial)
        #expect(store.entries.first?.segments.contains { $0.text == "Straddles retained audio" } == true)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
    }

    @Test(arguments: ["changed", "deleted", "cancelled"])
    func lateCleanupCannotPublish(mode: String) async throws {
        let (root, store, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = TextCleanupGate()
        let runner = MeetingEnhancementRunner(
            progressSink: .init { _, _ in }, passes: .inertForTesting,
            polish: { segments, _, _, _ in
                await gate.park()
                return .init(
                    replacements: [segments[0].id: "Late cleanup"], chunksTotal: 1, chunksApplied: 1, timedOut: false)
            })
        let task = Task {
            await runner.run(
                entry: entry, store: store,
                speakers: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")))
        }
        while await !gate.started { await Task.yield() }
        if mode == "changed" {
            var changed = entry
            changed.segments = [
                try #require(
                    MeetingTranscriptSegment(
                        source: .system, startSeconds: 0, endSeconds: 1, text: "New source revision"))
            ]
            try await store.persist(changed)
        } else if mode == "deleted" {
            try await store.delete(entry, toTrash: false)
        } else {
            task.cancel()
        }
        await gate.release()
        _ = await task.value
        if mode == "deleted" {
            #expect(store.entries.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: store.directory(for: entry.id).path))
        } else {
            #expect(store.entries.first?.cleanupResolution == nil)
            #expect(
                store.entries.first?.segments.first?.text
                    == (mode == "changed" ? "New source revision" : entry.segments.first?.text))
        }
    }

    @Test(arguments: [false, true])
    func unusableAudioCannotWaitForeverForSpeakerModels(corrupt: Bool) async throws {
        let (root, store, entry) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = store.archiveURL(for: entry.id, source: .system)
        if corrupt { try Data([1, 2, 3]).write(to: url) } else { try FileManager.default.removeItem(at: url) }
        let saved = await MeetingEnhancementRunner(
            progressSink: .init { _, _ in }, passes: .inertForTesting,
            polish: { _, _, _, _ in .init(replacements: [:], chunksTotal: 1, chunksApplied: 1, timedOut: false) }
        )
        .run(entry: entry, store: store, speakers: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")))
        #expect(saved.enhancement == .unsupported)
        #expect(saved.labellingComplete != true)
        #expect(saved.enhancementErrorMessage != nil)
        #expect(saved.segments == entry.segments)
        #expect(saved.cleanupSatisfied)
    }

    @Test func cloudRequestUsesCapturedAccountAndSummaryText() async throws {
        let backend = InMemoryKeychain()
        await Keychain.$backend.withValue(backend) {
            do {
                _ = try await LLMClient.runRaw(
                    provider: .openai, model: "operator/custom-summary",
                    systemPrompt: MeetingSummaryPrompt.system, userMessage: "Transcript: invoice due tomorrow.",
                    keychainAccount: "captured-summary-account")
                Issue.record("Missing captured credential must fail before any request")
            } catch { #expect(error.localizedDescription.contains("OpenAI")) }
        }
        #expect(backend.calls == ["read captured-summary-account"])
        let body = try LLMClient.openAICompatibleRequestBody(
            provider: .openai, model: "operator/custom-summary",
            systemPrompt: MeetingSummaryPrompt.system, transcript: "Transcript: invoice due tomorrow.")
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["model"] as? String == "operator/custom-summary")
        let messages = try #require(object["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] ?? "" } == ["system", "user"])
        #expect(messages.last?["content"] == "Transcript: invoice due tomorrow.")
    }

    @Test func legacyCloudPreferencesCannotChangeLocalConsentAndNewStartsAlwaysRequestLabels() throws {
        let suite = "text-snapshot-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: SettingsKeys.meetingSpeakerLabels)
        defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
        defaults.set(TransformProviderKind.anthropic.rawValue, forKey: SettingsKeys.meetingSummaryProvider)
        defaults.set("custom-summary", forKey: SettingsKeys.meetingSummaryModel)
        let captured = MeetingProcessingSnapshot.current(defaults: defaults)
        #expect(captured.speakerLabels)
        #expect(captured.summaryProvider == .anthropic)
        #expect(captured.summaryModelID == "custom-summary")
        let consent = MeetingStartConfiguration(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            microphone: .systemDefault, processing: captured
        ).consentMessage
        #expect(consent.contains("Transcript text, not audio"))
        #expect(consent.contains("Anthropic"))
        let legacy = try JSONDecoder().decode(
            MeetingProcessingSnapshot.self,
            from: Data(
                #"{"speakerLabels":false,"cleanupEnabled":false,"cleanupProvider":"groq","cleanupModel":"m","summaryModelID":"old-local-model"}"#
                    .utf8))
        #expect(legacy.summaryProvider == .local)
        #expect(legacy.speakerLabels == false)
        #expect(legacy.summaryModelID == "old-local-model")
        defaults.set(false, forKey: SettingsKeys.meetingSummaryEnabled)
        #expect(MeetingProcessingSnapshot.current(defaults: defaults).summaryModelID == nil)
    }
}

private actor TextCleanupGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false
    func park() async {
        await withCheckedContinuation {
            continuation = $0
            started = true
        }
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}
