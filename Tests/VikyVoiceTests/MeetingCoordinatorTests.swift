import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting coordinator", IsolatedSettings())
struct MeetingCoordinatorTests {
    @Test("capture lease is exclusive and release restores ownership")
    func exclusiveLease() async throws {
        let appState = AppState()
        let first = try await appState.acquireMeetingCaptureLease()
        #expect(appState.isMeetingCaptureLeased)
        do {
            _ = try await appState.acquireMeetingCaptureLease()
            Issue.record("a second meeting lease was accepted")
        } catch MeetingCaptureLeaseError.alreadyHeld {
            // expected
        }
        await first.release()
        #expect(!appState.isMeetingCaptureLeased)
    }

    @Test("state mapping preserves terminal partial and cancellation")
    func stateMapping() {
        #expect(MeetingCoordinator.state(for: .partial) == .partial)
        #expect(MeetingCoordinator.state(for: .cancelled) == .cancelled)
        #expect(MeetingCoordinator.state(for: .completed) == .completed)
    }

    @Test("the quiet clock resets on microphone speech and on a recent system buffer")
    func quietGateHonoursBothLanes() {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-quiet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let baseline = Date(timeIntervalSince1970: 2_000_000)
        let microphone = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(), store: MeetingStore(rootURL: root.appending(path: "microphone"))
        ) { _, _, _ in
            CompletedTranscriptOnlyMeetingSession()
        }
        microphone.handleForTesting(.sourceLevel(.microphone, dbFS: -40), at: baseline)
        #expect(microphone.quietSeconds == 0)
        microphone.handleForTesting(
            .sourceLevel(.microphone, dbFS: -55), at: baseline.addingTimeInterval(3))
        #expect(microphone.quietSeconds == 3)

        let recentSystem = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(), store: MeetingStore(rootURL: root.appending(path: "recent"))
        ) { _, _, _ in
            CompletedTranscriptOnlyMeetingSession()
        }
        recentSystem.handleForTesting(
            .sourceLevel(.system, dbFS: -40), at: baseline.addingTimeInterval(-5))
        recentSystem.refreshQuietClockForTesting(at: baseline)
        #expect(recentSystem.quietSeconds == 0)

        let staleSystem = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(), store: MeetingStore(rootURL: root.appending(path: "stale"))
        ) { _, _, _ in
            CompletedTranscriptOnlyMeetingSession()
        }
        staleSystem.handleForTesting(
            .sourceLevel(.system, dbFS: -40), at: baseline.addingTimeInterval(-20))
        staleSystem.refreshQuietClockForTesting(at: baseline)
        #expect(staleSystem.quietSeconds == 20)
    }

    @Test("a transcript-only meeting skips speaker labels and releases no audio")
    func transcriptOnlyMeetingSkipsSpeakerPass() async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "meeting-transcript-only-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let speakerStore = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(),
            store: store,
            speakerStore: speakerStore
        ) { _, _, _ in
            CompletedTranscriptOnlyMeetingSession()
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()

        let saved = try #require(store.entries.first)
        #expect(saved.enhancement == .unsupported)
        #expect(
            saved.enhancementErrorMessage == "This recording kept no audio, so speaker labels could not be produced.")
        #expect(saved.hasRecoveryAudio == false)
        for source in MeetingAudioSource.allCases {
            #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: source).path))
        }
    }

    @Test("a failed pass keeps both the live transcript and the recovery audio")
    func aFailedPassLosesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "meeting-enhancement-failed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let signal = MeetingStatePersistenceSignal(state: "failed")
        let store = MeetingStore(rootURL: root, writer: signal)
        let speakerStore = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let runner = FailingEnhancementRunner()
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(),
            store: store,
            speakerStore: speakerStore,
            makeEnhancementRunner: { _ in runner },
            makeSession: { _, _, _ in
                CompletedLiveArchiveMeetingSession()
            })

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await runner.waitForRun()
        await signal.waitForState()

        let saved = try #require(store.entries.first)
        #expect(saved.enhancement == .failed)
        #expect(saved.segments.map(\.text) == ["live transcript"])
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: .system).path))
    }

    @Test("reloading during a recording leaves the live entry alone")
    func loadDuringRecordingLeavesLiveEntryAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-load-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(),
            store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            makeEnhancementRunner: { _ in NoopEnhancementRunner() },
            makeSession: { _, _, _ in
                CompletedArchiveMeetingSession()
            })

        await coordinator.startWithConsentForTesting()
        let active = try #require(coordinator.activeEntry)
        await coordinator.load()

        let live = try #require(store.entries.first { $0.id == active.id })
        #expect(live.state == .preparing)
        #expect(
            !FileManager.default.fileExists(
                atPath: store.playbackURL(for: active.id, source: .system).path))
        await coordinator.stop()
    }

    @Test("a meeting and its speaker pass both keep resident models loaded")
    func memoryPressureWaitsForMeetingsAndPasses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-memory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let runner = SuspendedEnhancementRunner()
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: appState,
            store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            makeEnhancementRunner: { _ in runner },
            makeSession: { _, _, _ in
                CompletedArchiveMeetingSession()
            })
        appState.configureMeetingCoordinator(coordinator)
        #expect(appState.isIdleForMemoryPressure)

        await coordinator.startWithConsentForTesting()
        #expect(appState.isIdleForMemoryPressure == false)

        await coordinator.stop()
        await runner.waitUntilRunning()
        #expect(appState.isIdleForMemoryPressure == false)

        runner.release()
        await coordinator.waitForEnhancementsForTesting()
        #expect(appState.isIdleForMemoryPressure)
    }

    @Test("live events feed the transcript and a stopped labeller leaves a notice", arguments: MeetingRuntime.allCases)
    func liveEventsFeedTheLiveTranscript(runtime: MeetingRuntime) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-live-events-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: MeetingStore(rootURL: root), transcripts: runtime.transcripts
        ) { _, _, _ in
            CompletedTranscriptOnlyMeetingSession()
        }
        let raw = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 0, endSeconds: 20, text: "raw words"))
        let labelled = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 0, endSeconds: 20, text: "labelled words", speakerID: "new"))

        coordinator.handleForTesting(.transcriptPreview(.system, text: "raw wo"))
        coordinator.handleForTesting(.transcriptSegment(raw))
        #expect(coordinator.liveTranscript.rows.map(\.kind) == [.unlabelled])
        coordinator.handleForTesting(
            .windowLabelled(
                MeetingLabelledWindow(
                    source: .system, index: 0, startSeconds: 0, endSeconds: 30, segments: [labelled])))
        coordinator.handleForTesting(.speakerRemapped(from: "new", to: "stored", name: "Ada"))
        #expect(coordinator.liveTranscript.rows.map(\.text) == ["labelled words"])
        #expect(coordinator.liveTranscript.rows.map(\.speakerID) == ["stored"])
        #expect(coordinator.segments == [raw])

        #expect(coordinator.labellingNotice == nil)
        coordinator.handleForTesting(
            .labellingStopped(
                source: .system,
                EngineFailure(
                    module: .session, kind: .recoverable, code: "meeting-labeller-backlog", message: "backlog")))
        #expect(coordinator.labellingNotice == MeetingCoordinator.labellingStoppedNotice)
    }

    @Test("settle remembers the meeting's voices under their final ids")
    func settleReinforcesSpeakers() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-reinforce-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let speakerStore = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(),
            store: MeetingStore(rootURL: root),
            speakerStore: speakerStore,
            makeEnhancementRunner: { _ in NoopEnhancementRunner() },
            makeSession: { _, _, _ in
                SpeakersResultMeetingSession()
            })

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()

        #expect(speakerStore.known().map(\.id) == ["stored-voice"])
    }

    @Test("a meeting labelled live on every lane gets the finish pass only")
    func completeLabellingRunsTheFinishPass() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-finish-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: true)
        let store = MeetingStore(rootURL: root)
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            LabelledArchiveMeetingSession(state: .completed, labellingComplete: true)
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()

        #expect(passes.repairCount == 1)
        #expect(passes.labelCount == 0)
        let saved = try #require(store.entries.first)
        #expect(saved.labellingComplete == true)
        #expect(saved.enhancement == .done)
        #expect(saved.segments.map(\.text) == ["labelled live"])
        #expect(!FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: .system).path))
    }

    @Test("a meeting not labelled live on every lane is labelled offline from its archive")
    func incompleteLabellingRunsTheOfflinePass() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-full-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: true)
        let store = MeetingStore(rootURL: root)
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            LabelledArchiveMeetingSession(state: .completed, labellingComplete: false)
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()

        #expect(passes.labelCount == 1)
        #expect(passes.repairCount == 0)
        let saved = try #require(store.entries.first)
        #expect(saved.enhancement == .done)
        #expect(saved.segments.map(\.text) == ["labelled offline"])
    }

    @Test("missing models leave the meeting waiting with its audio, and a reload does not retry it")
    func missingModelsAwaitInstall() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-awaiting-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: false)
        let store = MeetingStore(rootURL: root)
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            LabelledArchiveMeetingSession(state: .completed, labellingComplete: false)
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()
        let waiting = try #require(store.entries.first)
        #expect(waiting.enhancement == .awaitingModels)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: waiting.id, source: .system).path))

        await coordinator.load()
        await coordinator.waitForEnhancementsForTesting()
        #expect(passes.labelCount == 0)
        #expect(store.entries.first?.enhancement == .awaitingModels)

        passes.setDiarizerInstalled(true)
        await coordinator.runAwaitingPasses()
        await coordinator.waitForEnhancementsForTesting()
        await coordinator.runAwaitingPasses()
        await coordinator.waitForEnhancementsForTesting()
        #expect(passes.labelCount == 1)
        #expect(store.entries.first?.enhancement == .done)
    }

    @Test("an unverified partial primary keeps text and recovery audio rather than claiming label completion")
    func partialMeetingRunsThePass() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-partial-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: true)
        let store = MeetingStore(rootURL: root)
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            LabelledArchiveMeetingSession(state: .partial, labellingComplete: false)
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()

        #expect(passes.labelCount == 0)
        let saved = try #require(store.entries.first)
        #expect(saved.state == .partial)
        #expect(saved.primaryTranscriptionComplete == false)
        #expect(!saved.segments.isEmpty)
        #expect(saved.enhancement == .unsupported)
        #expect(saved.enhancementErrorMessage != nil)
        #expect(saved.hasRecoveryAudio == true)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: .system).path))
        #expect(FileManager.default.fileExists(atPath: store.playbackURL(for: saved.id, source: .system).path))
    }

    @Test("Retry replays a crash-recovered meeting's audio into its transcript")
    func replayRecoversACrashedMeeting() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-replay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let crashed = try await MeetingStore(rootURL: root).begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        let store = MeetingStore(rootURL: root)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: crashed.id, source: .system))
        await store.load()
        let recovered = try #require(store.entries.first)
        #expect(recovered.state == .partial)
        #expect(recovered.segments.isEmpty)
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: store,
            makeEnhancementRunner: { _ in NoopEnhancementRunner() },
            makeSession: { _, _, _ in ReplayingMeetingSession() })

        await coordinator.retry(recovered)

        let replayed = try #require(store.entries.first)
        #expect(replayed.segments.map(\.text) == ["replayed words"])
        #expect(replayed.state == .completed)
        #expect(coordinator.activeEntry == nil)
    }

    @Test("waiting passes whose models arrive during a meeting run once that meeting ends")
    func awaitingPassesWaitForTheLiveMeeting() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-awaiting-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: false)
        let store = MeetingStore(rootURL: root)
        let sessions = MeetingSessionSequence()
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            sessions.next() == 1
                ? LabelledArchiveMeetingSession(state: .completed, labellingComplete: false)
                : ScriptedMeetingSession() as any MeetingSessionProtocol
        }
        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()
        let waiting = try #require(store.entries.first)
        #expect(waiting.enhancement == .awaitingModels)

        await coordinator.startWithConsentForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })
        passes.setDiarizerInstalled(true)
        await coordinator.runAwaitingPasses()
        await coordinator.waitForEnhancementsForTesting()
        #expect(passes.labelCount == 0)
        #expect(store.entries.first { $0.id == waiting.id }?.enhancement == .awaitingModels)

        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()
        #expect(passes.labelCount == 1)
        #expect(store.entries.first { $0.id == waiting.id }?.enhancement == .done)
    }

    @Test("a failed pass is retried only by Retry, not by a reload")
    func failedPassWaitsForRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-retry-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: true, labelFails: true)
        let store = MeetingStore(rootURL: root)
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            LabelledArchiveMeetingSession(state: .completed, labellingComplete: false)
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()
        #expect(store.entries.first?.enhancement == .failed)

        await coordinator.load()
        await coordinator.waitForEnhancementsForTesting()
        #expect(passes.labelCount == 1)

        passes.setLabelFails(false)
        let failed = try #require(store.entries.first)
        await coordinator.retryEnhancement(failed)
        await coordinator.waitForEnhancementsForTesting()
        #expect(passes.labelCount == 2)
        #expect(store.entries.first?.enhancement == .done)
    }

    @Test("a finished pass leaves the live transcript on the saved transcript")
    func passCompletionReplacesLiveRows() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-live-final-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: true)
        let store = MeetingStore(rootURL: root)
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            LabelledArchiveMeetingSession(state: .completed, labellingComplete: false)
        }

        await coordinator.startWithConsentForTesting()
        coordinator.handleForTesting(
            .transcriptSegment(
                try #require(
                    MeetingTranscriptSegment(
                        source: .system, startSeconds: 0, endSeconds: 1, text: "raw live"))))
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()

        #expect(coordinator.liveTranscript.rows.map(\.text) == ["labelled offline"])
        #expect(coordinator.liveTranscript.rows.map(\.kind) == [.labelled])
        #expect(coordinator.liveTranscript.speakerIDs == ["offline-voice"])
    }

    @Test("a pass for an earlier meeting leaves the live transcript of the latest one alone")
    func otherMeetingPassLeavesLiveRows() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-live-other-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let passes = RecordingSpeakerPasses(diarizerInstalled: false)
        let store = MeetingStore(rootURL: root)
        let sessions = MeetingSessionSequence()
        let coordinator = passCoordinator(root: root, store: store, passes: passes) {
            sessions.next() == 1
                ? LabelledArchiveMeetingSession(state: .completed, labellingComplete: false)
                : CompletedTranscriptOnlyMeetingSession() as any MeetingSessionProtocol
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()
        #expect(store.entries.first?.enhancement == .awaitingModels)

        await coordinator.startWithConsentForTesting()
        coordinator.handleForTesting(
            .transcriptSegment(
                try #require(
                    MeetingTranscriptSegment(
                        source: .microphone, startSeconds: 0, endSeconds: 1, text: "second meeting"))))
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()

        passes.setDiarizerInstalled(true)
        await coordinator.runAwaitingPasses()
        await coordinator.waitForEnhancementsForTesting()

        #expect(passes.labelCount == 1)
        #expect(coordinator.liveTranscript.rows.map(\.text) == ["transcript only"])
    }

    @Test("deleting a meeting while its pass runs leaves nothing on disk")
    func deleteDuringPassStaysDeleted() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-delete-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = SpeakerPassGate()
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true },
            label: { _, _, _ in
                await gate.enterAndWait()
                return MeetingEnhancementResult(segments: [
                    MeetingTranscriptSegment(
                        source: .system, startSeconds: 0, endSeconds: 1, text: "labelled offline", speakerID: "voice")!
                ])
            },
            repairSeams: { segments, _, _, _ in segments })
        let store = MeetingStore(rootURL: root)
        let coordinator = MeetingCoordinator(
            appState: AppState(),
            store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: passes,
            makeSession: { _, _, _ in LabelledArchiveMeetingSession(state: .completed, labellingComplete: false) },
            resolveLabelling: { _ in nil })

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await gate.waitUntilEntered()
        let entry = try #require(store.entries.first)
        try await store.delete(entry, toTrash: false)
        #expect(!FileManager.default.fileExists(atPath: store.directory(for: entry.id).path))

        await gate.release()
        await coordinator.waitForEnhancementsForTesting()

        #expect(!FileManager.default.fileExists(atPath: store.directory(for: entry.id).path))
        #expect(store.entries.isEmpty)
    }

    @Test("a meeting deleted while its pass runs leaves none of its voices behind")
    func deleteDuringPassStoresNoVoices() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-delete-voices-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = SpeakerPassGate()
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true },
            label: { _, _, _ in
                await gate.enterAndWait()
                return MeetingEnhancementResult(
                    segments: [
                        MeetingTranscriptSegment(
                            source: .system, startSeconds: 0, endSeconds: 1, text: "labelled offline",
                            speakerID: "voice")!
                    ],
                    speakers: [MeetingSpeakerProfile(id: "voice", embedding: [0.6, 0.8])])
            },
            repairSeams: { segments, _, _, _ in segments })
        let store = MeetingStore(rootURL: root)
        let speakerStore = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: store, speakerStore: speakerStore, speakerPasses: passes
        ) { _, _, _ in
            LabelledArchiveMeetingSession(state: .completed, labellingComplete: false)
        }

        await coordinator.startWithConsentForTesting()
        await coordinator.stop()
        await gate.waitUntilEntered()
        try await store.delete(try #require(store.entries.first), toTrash: false)
        await gate.release()
        await coordinator.waitForEnhancementsForTesting()

        #expect(speakerStore.speakers.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "speakers.json").path))
    }

    private func passCoordinator(
        root: URL,
        store: MeetingStore,
        passes: RecordingSpeakerPasses,
        session: @escaping @Sendable () -> any MeetingSessionProtocol
    ) -> MeetingCoordinator {
        MeetingCoordinator(
            appState: AppState(),
            store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: passes.passes,
            makeSession: { _, _, _ in session() },
            resolveLabelling: { _ in nil })
    }

    @Test("lease blocks listening and voice-sample entry points")
    func leaseBlocksListeningAndVoiceSample() async throws {
        let appState = AppState()
        let lease = try await appState.acquireMeetingCaptureLease()
        #expect(!AppState.mayStartListening(whileMeetingLeaseHeld: true))
        #expect(AppState.mayStartListening(whileMeetingLeaseHeld: false))
        #expect(await appState.startVoiceSample() == false)
        await lease.release()
    }

    @Test("factory failure removes the marker when no recovery archive exists")
    func failedStartRemovesEmptyMarker() async {
        let key = SettingsKeys.meetingProvider
        let previous = SettingsPreferences.defaults.string(forKey: key)
        SettingsPreferences.defaults.set(MeetingProviderKind.localParakeet.rawValue, forKey: key)
        defer {
            if let previous {
                SettingsPreferences.defaults.set(previous, forKey: key)
            } else {
                SettingsPreferences.defaults.removeObject(forKey: key)
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-failed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let appState = AppState()
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            throw MeetingProviderError.localModelNotDownloaded
        }
        await coordinator.startWithConsentForTesting()
        #expect(store.entries.first?.state == .failed)
        if let entry = store.entries.first {
            #expect(
                !FileManager.default.fileExists(
                    atPath: store.directory(for: entry.id).appending(path: ".recording").path))
            #expect(entry.hasRecoveryAudio == false)
        }
        #expect(!appState.isMeetingCaptureLeased)
        #expect(coordinator.activeEntry == nil)
    }

    @Test("failed start retains a real archive for Retry without leaving the active marker")
    func failedStartRetainsRecoveryArchive() async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "meeting-failed-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            FailedAfterArchiveSession()
        }
        await coordinator.startWithConsentForTesting()
        let entry = try #require(store.entries.first)
        #expect(entry.state == .failed)
        #expect(entry.hasSystemAudio)
        #expect(entry.hasRecoveryAudio)
        #expect(
            !FileManager.default.fileExists(atPath: store.directory(for: entry.id).appending(path: ".recording").path))
    }

    @Test("cancel persists the engine result and relaunch exposes Retry audio")
    func cancelPersistsRecoveryResult() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            CancellingMeetingSession()
        }
        await coordinator.startWithConsentForTesting()
        #expect(coordinator.isActive)
        await coordinator.cancel()
        let entry = try #require(store.entries.first)
        #expect(entry.state == .cancelled)
        #expect(entry.segments.map(\.text) == ["cancelled transcript"])
        #expect(entry.hasSystemAudio)
        #expect(entry.hasRecoveryAudio)
        #expect(
            !FileManager.default.fileExists(atPath: store.directory(for: entry.id).appending(path: ".recording").path))
        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        #expect(reloaded.entries.first?.hasRecoveryAudio == true)
        #expect(reloaded.entries.first?.hasSystemAudio == true)

    }

    @Test("concurrent Stop actions settle one session and store transaction")
    func concurrentStopSettlesOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let scripted = CountingSuspendingMeetingSession()
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in scripted
        }
        await coordinator.startWithConsentForTesting()
        let first = Task { await coordinator.stop() }
        await scripted.waitUntilStopEntered()
        let second = Task { await coordinator.stop() }
        #expect(await scripted.stopCallCount == 1)
        await scripted.finishStop()
        await first.value
        await second.value
        #expect(store.entries.first?.state == .completed)
        #expect(coordinator.activeEntry == nil)
    }

    @Test("settlement keeps meeting busy until playback encoding finishes")
    func settlementKeepsResourcesBusyDuringPlaybackEncoding() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-stop-encoding-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let gate = PlaybackEncodingGate()
        let calls = SessionFactoryCallCounter()
        let store = MeetingStore(
            rootURL: root,
            playbackEncoder: { source, destination in
                await gate.enter()
                await gate.waitForRelease()
                try await MeetingPlaybackAudio.encode(source: source, destination: destination)
            })
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: appState,
            store: store,
            makeEnhancementRunner: { _ in NoopEnhancementRunner() },
            makeSession: { _, _, _ in
                calls.increment()
                return CompletedArchiveMeetingSession()
            })

        await coordinator.startWithConsentForTesting()
        let stopTask = Task { await coordinator.stop() }
        await gate.waitUntilEntered()

        #expect(!coordinator.canStartMeeting)
        await coordinator.startWithConsentForTesting()
        #expect(calls.value == 1)
        #expect(appState.isMeetingCaptureLeased)

        await gate.release()
        await stopTask.value
        #expect(store.entries.first?.state == .completed)
        #expect(coordinator.canStartMeeting)
        #expect(!appState.isMeetingCaptureLeased)
    }

    @Test("quit timeout releases the lease without awaiting a wedged stop")
    func quitTimeoutReleasesLease() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-quit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            NeverSettlingMeetingSession()
        }
        await coordinator.startWithConsentForTesting()
        #expect(coordinator.isActive)
        let started = ContinuousClock.now
        await coordinator.prepareForQuit(deadline: .milliseconds(10))
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(coordinator.activeEntry == nil)
        #expect(!appState.isMeetingCaptureLeased)
    }

    @Test(
        "Stop while the meeting is still starting ends it, and it never reaches recording",
        arguments: [false, true])
    func stopDuringPreparingEndsTheMeeting(engineReportsCancelledStart: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-stop-preparing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let session = GatedStartMeetingSession(throwsWhenStopped: engineReportsCancelledStart)
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: store,
            makeEnhancementRunner: { _ in NoopEnhancementRunner() },
            makeSession: { _, _, _ in session })
        let started = CallCounter()
        coordinator.onMeetingStarted = { started.count += 1 }

        let starting = Task { await coordinator.startWithConsentForTesting() }
        await session.waitUntilStartEntered()
        #expect(coordinator.state == .preparing)
        await coordinator.stop()
        await session.releaseStart()
        await starting.value

        #expect(coordinator.state == .completed)
        #expect(coordinator.activeEntry == nil)
        #expect(coordinator.lastError == nil)
        #expect(started.count == 0)
        #expect(await session.stopCount == 1)
        #expect(await session.cancelCount == 0)
        #expect(!appState.isMeetingCaptureLeased)
        let saved = try #require(store.entries.first)
        #expect(saved.state == .completed)
        #expect(saved.errorMessage == nil)
        #expect(saved.segments.map(\.text) == ["said while starting"])
    }

    @Test("Stop is offered while the meeting prepares or records, not while it settles")
    func stopIsOfferedOnlyWhileItCanStop() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-can-stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let preparing = ScriptedMeetingSession(holdsStart: true)
        let settling = CountingSuspendingMeetingSession()
        let sessions = MeetingSessionSequence()
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: MeetingStore(rootURL: root),
            makeEnhancementRunner: { _ in NoopEnhancementRunner() },
            makeSession: { _, _, _ in
                sessions.next() == 1 ? preparing : settling as any MeetingSessionProtocol
            })
        #expect(coordinator.canStop == false)

        let starting = Task { await coordinator.startWithConsentForTesting() }
        await preparing.waitUntilStartEntered()
        #expect(coordinator.canStop)
        preparing.releaseStart()
        await starting.value
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })
        #expect(coordinator.canStop)
        await coordinator.stop()
        #expect(coordinator.canStop == false)

        await coordinator.startWithConsentForTesting()
        let stopping = Task { await coordinator.stop() }
        await settling.waitUntilStopEntered()
        #expect(coordinator.isActive)
        #expect(coordinator.canStop == false)
        await settling.finishStop()
        await stopping.value
    }

    @Test("quit saves the meeting without waiting for its playback audio, which the next launch derives")
    func quitLeavesPlaybackForTheNextLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-quit-playback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let gate = PlaybackEncodingGate()
        let store = MeetingStore(
            rootURL: root,
            playbackEncoder: { _, _ in
                await gate.enter()
                await gate.waitForRelease()
            })
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: store,
            makeEnhancementRunner: { _ in NoopEnhancementRunner() },
            makeSession: { _, _, _ in
                CompletedArchiveMeetingSession()
            })
        await coordinator.startWithConsentForTesting()

        let started = ContinuousClock.now
        // Unblocks a quit that waits for the encoder, so a regression fails instead of hanging.
        let unblock = Task {
            try? await Task.sleep(for: .seconds(3))
            await gate.release()
        }
        await coordinator.prepareForQuit(deadline: .milliseconds(500))
        let elapsed = ContinuousClock.now - started
        unblock.cancel()

        #expect(elapsed < .seconds(2))
        #expect(await gate.entered == false)
        #expect(!appState.isMeetingCaptureLeased)
        let saved = try #require(store.entries.first)
        #expect(saved.state == .completed)
        #expect(saved.playbackPendingSources == [.system])
        #expect(saved.enhancement == .pending)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: .system).path))
        #expect(
            !FileManager.default.fileExists(
                atPath: store.directory(for: saved.id).appending(path: ".recording").path))

        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()
        let recovered = try #require(relaunched.entries.first)
        #expect(recovered.state == .completed)
        #expect(recovered.playbackPendingSources == nil)
        #expect(FileManager.default.fileExists(atPath: relaunched.playbackURL(for: saved.id, source: .system).path))
    }
}

private actor MeetingStatePersistenceSignal: MeetingFileWriting {
    let state: String
    private var reached = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(state: String) { self.state = state }

    func write(_ data: Data, to url: URL) async throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["enhancement"] as? String == state
        else { return }
        reached = true
        continuation?.resume()
        continuation = nil
    }

    func waitForState() async {
        if reached { return }
        await withCheckedContinuation { continuation = $0 }
    }
}

@MainActor
private final class NoopEnhancementRunner: MeetingEnhancementRunning {
    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry {
        entry
    }
}

@MainActor
final class SuspendedEnhancementRunner: MeetingEnhancementRunning {
    private var running = false
    private var runningWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry {
        running = true
        runningWaiter?.resume()
        runningWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
        return entry
    }

    func waitUntilRunning() async {
        if running { return }
        await withCheckedContinuation { runningWaiter = $0 }
    }

    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private struct ForcedEnhancementFailure: LocalizedError {
    var errorDescription: String? { "forced enhancement failure" }
}

@MainActor
private final class FailingEnhancementRunner: MeetingEnhancementRunning {
    private var didRun = false
    private var continuation: CheckedContinuation<Void, Never>?

    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry {
        didRun = true
        continuation?.resume()
        continuation = nil
        var failed = entry
        failed.enhancement = .failed
        failed.enhancementErrorMessage = ForcedEnhancementFailure().localizedDescription
        try? await store.persist(failed)
        return failed
    }

    func waitForRun() async {
        if didRun { return }
        await withCheckedContinuation { continuation = $0 }
    }
}

private actor CompletedLiveArchiveMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }

    func start(_ request: MeetingStartRequest) async throws {
        try writeMeetingPlaybackCAF(to: request.systemAudioURL)
    }

    func stop() async -> MeetingResult {
        let segment = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "live transcript")!
        return MeetingResult(
            state: .completed,
            durationSeconds: 1,
            segments: [segment],
            archiveContainsFrames: [.system: true])
    }

    func cancel() async -> MeetingResult {
        MeetingResult(state: .cancelled, durationSeconds: 1, segments: [])
    }

    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        MeetingResult(state: .partial, durationSeconds: 0, segments: [])
    }
}

private actor SpeakersResultMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult {
        MeetingResult(
            state: .completed, durationSeconds: 1, segments: [],
            speakers: [MeetingSpeakerProfile(id: "stored-voice", embedding: [0.6, 0.8])])
    }
    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

private final class RecordingSpeakerPasses: Sendable {
    private struct State {
        var diarizerInstalled: Bool
        var labelFails: Bool
        var labelCount = 0
        var repairCount = 0
    }
    private let state: Mutex<State>

    init(diarizerInstalled: Bool, labelFails: Bool = false) {
        state = Mutex(State(diarizerInstalled: diarizerInstalled, labelFails: labelFails))
    }

    var labelCount: Int { state.withLock { $0.labelCount } }
    var repairCount: Int { state.withLock { $0.repairCount } }
    func setDiarizerInstalled(_ value: Bool) { state.withLock { $0.diarizerInstalled = value } }
    func setLabelFails(_ value: Bool) { state.withLock { $0.labelFails = value } }

    var passes: MeetingSpeakerPasses {
        MeetingSpeakerPasses(
            diarizerInstalled: { self.state.withLock { $0.diarizerInstalled } },
            label: { _, _, _ in
                let fails = self.state.withLock { state in
                    state.labelCount += 1
                    return state.labelFails
                }
                if fails { throw ForcedEnhancementFailure() }
                let segment = MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 1, text: "labelled offline",
                    speakerID: "offline-voice")!
                return MeetingEnhancementResult(segments: [segment])
            },
            repairSeams: { segments, _, _, _ in
                self.state.withLock { $0.repairCount += 1 }
                return segments
            })
    }
}

/// Numbers the sessions a coordinator makes, from 1.
private final class MeetingSessionSequence: Sendable {
    private let count = Mutex(0)
    func next() -> Int {
        count.withLock {
            $0 += 1
            return $0
        }
    }
}

/// Holds a speaker pass inside its label step until the test releases it.
private actor SpeakerPassGate {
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

private actor LabelledArchiveMeetingSession: MeetingSessionProtocol {
    let state: MeetingState
    let labellingComplete: Bool

    init(state: MeetingState, labellingComplete: Bool) {
        self.state = state
        self.labellingComplete = labellingComplete
    }

    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }

    func start(_ request: MeetingStartRequest) async throws {
        try writeMeetingPlaybackCAF(to: request.systemAudioURL)
    }

    func stop() async -> MeetingResult {
        let raw = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "raw live")!
        let labelled = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "labelled live", speakerID: "live-voice")!
        let failures: [MeetingAudioSource: EngineFailure] =
            state == .partial
            ? [
                .microphone: EngineFailure(
                    module: .audioInput, kind: .recoverable, code: "fixture", message: "microphone failed")
            ]
            : [:]
        return MeetingResult(
            state: state,
            durationSeconds: 1,
            segments: [raw],
            sourceFailures: failures,
            archiveContainsFrames: [.system: true],
            labelledWindows: labellingComplete
                ? [
                    MeetingLabelledWindow(
                        source: .system, index: 0, startSeconds: 0, endSeconds: 1, segments: [labelled])
                ]
                : [],
            labellingComplete: [.system: labellingComplete])
    }

    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

private actor PlaybackEncodingGate {
    private var didEnter = false
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    var entered: Bool { didEnter }

    func enter() {
        didEnter = true
        enteredContinuation?.resume()
        enteredContinuation = nil
    }

    func waitUntilEntered() async {
        if didEnter { return }
        await withCheckedContinuation { enteredContinuation = $0 }
    }

    func waitForRelease() async {
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private final class SessionFactoryCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private actor CompletedTranscriptOnlyMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult {
        let segment = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "transcript only")!
        return MeetingResult(state: .completed, durationSeconds: 1, segments: [segment])
    }
    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

actor CompletedArchiveMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }

    func start(_ request: MeetingStartRequest) async throws {
        try writeMeetingPlaybackCAF(to: request.systemAudioURL)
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

private actor FailedAfterArchiveSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {
        try Data([1, 2, 3]).write(to: request.systemAudioURL)
        throw EngineFailure(
            module: .audioInput, kind: .recoverable, code: "failed-after-archive", message: "failed after archive")
    }
    func stop() async -> MeetingResult {
        .init(state: .failed, durationSeconds: 1, segments: [], archiveContainsFrames: [.system: true])
    }
    func cancel() async -> MeetingResult {
        .init(state: .failed, durationSeconds: 1, segments: [], archiveContainsFrames: [.system: true])
    }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

private actor CancellingMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {
        try Data([1, 2, 3]).write(to: request.systemAudioURL)
    }
    func stop() async -> MeetingResult { .init(state: .completed, durationSeconds: 1, segments: []) }
    func cancel() async -> MeetingResult {
        let segment = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "cancelled transcript")!
        return .init(state: .cancelled, durationSeconds: 1, segments: [segment], archiveContainsFrames: [.system: true])
    }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

private actor CountingSuspendingMeetingSession: MeetingSessionProtocol {
    private var stopContinuation: CheckedContinuation<MeetingResult, Never>?
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private(set) var stopCallCount = 0
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult {
        stopCallCount += 1
        enteredContinuation?.resume()
        enteredContinuation = nil
        return await withCheckedContinuation { stopContinuation = $0 }
    }
    func waitUntilStopEntered() async {
        if stopCallCount > 0 { return }
        await withCheckedContinuation { enteredContinuation = $0 }
    }
    func finishStop() {
        stopContinuation?.resume(returning: .init(state: .completed, durationSeconds: 1, segments: []))
        stopContinuation = nil
    }
    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

private actor NeverSettlingMeetingSession: MeetingSessionProtocol {
    private var stopContinuation: CheckedContinuation<MeetingResult, Never>?
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult {
        await withCheckedContinuation { continuation in stopContinuation = continuation }
    }
    func cancel() async -> MeetingResult {
        let result = MeetingResult(state: .cancelled, durationSeconds: 0, segments: [])
        stopContinuation?.resume(returning: result)
        stopContinuation = nil
        return result
    }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

@MainActor
private final class CallCounter {
    var count = 0
}

/// Holds `start` until the test releases it. With `throwsWhenStopped`, a start that a stop or
/// cancel overtook throws the engine's `meeting-start-cancelled`, as `MeetingSession` does.
private actor GatedStartMeetingSession: MeetingSessionProtocol {
    let throwsWhenStopped: Bool
    private var startEntered = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var stopped = false
    private(set) var stopCount = 0
    private(set) var cancelCount = 0

    init(throwsWhenStopped: Bool) { self.throwsWhenStopped = throwsWhenStopped }

    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }

    func start(_ request: MeetingStartRequest) async throws {
        startEntered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
        if throwsWhenStopped, stopped {
            throw EngineFailure(
                module: .session, kind: .recoverable, code: "meeting-start-cancelled",
                message: "meeting start was interrupted by stop or cancel")
        }
    }

    func waitUntilStartEntered() async {
        if startEntered { return }
        await withCheckedContinuation { enteredWaiter = $0 }
    }

    func releaseStart() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }

    func stop() async -> MeetingResult {
        stopCount += 1
        stopped = true
        let segment = MeetingTranscriptSegment(
            source: .microphone, startSeconds: 0, endSeconds: 1, text: "said while starting")!
        return MeetingResult(state: .completed, durationSeconds: 1, segments: [segment])
    }

    func cancel() async -> MeetingResult {
        cancelCount += 1
        stopped = true
        return MeetingResult(state: .cancelled, durationSeconds: 0, segments: [])
    }

    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        MeetingResult(state: .partial, durationSeconds: 0, segments: [])
    }
}

private actor ReplayingMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult { .init(state: .completed, durationSeconds: 0, segments: []) }
    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        let segment = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "replayed words")!
        return MeetingResult(state: .completed, durationSeconds: 1, segments: [segment])
    }
}
