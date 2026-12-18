import AppKit
import Foundation
import Observation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting recovery", .serialized, IsolatedSettings(), .timeLimit(.minutes(1)))
struct MeetingRecoveryTests {
    private static let silentSystem = EngineFailure(
        module: .session, kind: .recoverable, code: "meeting-source-silent",
        message: "meeting audio source=system delivered buffers but every sample was zero")

    private func makeRoot() throws -> URL {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "meeting-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func segment(
        _ text: String, source: MeetingAudioSource = .system, from start: Double = 0, to end: Double = 30
    ) throws -> MeetingTranscriptSegment {
        try #require(MeetingTranscriptSegment(source: source, startSeconds: start, endSeconds: end, text: text))
    }

    private func emitBurst(to session: ScriptedMeetingSession) throws {
        for index in 0..<100 {
            let start = Double(index) * 30
            session.emit(.transcriptSegment(try segment("segment \(index)", from: start, to: start + 30)))
        }
    }

    private func settleMainActor() async { for _ in 0..<200 { await Task.yield() } }

    private func interruptedMeeting(in store: MeetingStore) async throws -> MeetingEntry {
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        entry = try await store.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 1_800,
                segments: [try segment("kept words", to: 1)],
                sourceFailures: [
                    .system: EngineFailure(
                        module: .stt, kind: .recoverable, code: "meeting-stt-window-backlog", message: "backlog")
                ],
                archiveContainsFrames: [.system: true],
                laneOutcomes: [.system: .truncated, .microphone: .captured]))
        entry.enhancement = .unsupported
        try await store.persist(entry)
        return entry
    }

    @Test("a crash keeps the live transcript of a meeting that records no audio")
    func crashKeepsLiveTranscriptWithoutArchives() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        let first = try segment("we ship on Friday")
        let second = try segment("Ana owns the rollout", source: .microphone, from: 30, to: 58)
        session.emit(.transcriptSegment(first))
        session.emit(.transcriptSegment(second))
        _ = await waitForObserved(within: .seconds(5)) { store.entries.first?.segments.count == 2 }

        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()

        let recovered = try #require(relaunched.entries.first)
        #expect(recovered.segments == [first, second])
        #expect(recovered.state == .partial)
        #expect(recovered.primaryTranscriptionComplete == false)
        #expect(recovered.durationSeconds == 58)
        await coordinator.stop()
        #expect(store.entries.first?.segments.map(\.text) == ["final words"])
        #expect(store.entries.first?.state == .completed)
    }

    @Test("a burst of segments on a slow disk keeps one write in flight and one pending")
    func burstCoalescesCheckpoints() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = SlowWriter()
        let store = MeetingStore(rootURL: root, writer: writer)
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        let id = try #require(store.entries.first?.id)
        let before = try #require(store.generations[id])
        await writer.hold.arm()

        try emitBurst(to: session)
        await writer.hold.waitUntilHeld()
        _ = await waitForObserved(within: .seconds(5)) { coordinator.segments.count == 100 }
        await settleMainActor()
        #expect(store.generations[id] == before + 1)

        await writer.hold.release()
        _ = await waitForObserved(within: .seconds(5)) { store.entries.first?.segments.count == 100 }
        #expect(store.entries.first?.segments.count == 100)
        #expect(store.generations[id] == before + 2)
        await coordinator.stop()
    }

    @Test("a final save behind a slow checkpoint is the one that stays on disk", arguments: ["stop", "quit"])
    func finalSaveWinsOverASlowCheckpoint(action: String) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = SlowWriter()
        let store = MeetingStore(rootURL: root, writer: writer)
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        await writer.hold.arm()
        try emitBurst(to: session)
        await writer.hold.waitUntilHeld()
        _ = await waitForObserved(within: .seconds(5)) { coordinator.segments.count == 100 }

        let ending = Task {
            if action == "stop" { await coordinator.stop() } else { await coordinator.prepareForQuit() }
        }
        await session.waitUntilStopEntered()
        await writer.hold.release()
        await ending.value
        await settleMainActor()

        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()
        #expect(relaunched.entries.first?.state == .completed)
        #expect(relaunched.entries.first?.segments.map(\.text) == ["final words"])
        #expect(coordinator.canStartMeeting)
    }

    @Test("a crashed meeting reports the length of its retained audio")
    func crashedMeetingReportsArchiveDuration() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system), frames: 48_000)

        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()

        #expect(relaunched.entries.first?.durationSeconds == 3)
    }

    @Test("quitting while Stop is still finishing saves the finished transcript")
    func quitWaitsForAStopInProgress() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let session = ScriptedMeetingSession(holdsStop: true)
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        let stopping = Task { await coordinator.stop() }
        await session.waitUntilStopEntered()

        let quitting = Task { () -> MeetingEntry? in
            await coordinator.prepareForQuit(deadline: .seconds(5))
            return store.entries.first
        }
        await Task.yield()
        session.releaseStop()
        let atQuit = await quitting.value
        await stopping.value

        #expect(atQuit?.state == .completed)
        #expect(atQuit?.segments.map(\.text) == ["final words"])
    }

    @Test("a Stop that never finishes cannot hold quit past its deadline")
    func quitBoundsAWedgedStop() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ScriptedMeetingSession(holdsStop: true)
        let coordinator = makeTestMeetingCoordinator(root: root, store: MeetingStore(rootURL: root)) { _, _, _ in
            session
        }
        await coordinator.startWithConsentForTesting()
        let stopping = Task { await coordinator.stop() }
        await session.waitUntilStopEntered()

        let started = ContinuousClock.now
        await coordinator.prepareForQuit(deadline: .milliseconds(10))
        #expect(ContinuousClock.now - started < .seconds(2))

        session.releaseStop()
        await stopping.value
    }

    @Test("a crash while playback audio is encoded keeps the meeting complete and resumes its labels")
    func crashDuringPlaybackEncodingKeepsCompletion() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = EncodingHold()
        let store = MeetingStore(
            rootURL: root,
            playbackEncoder: { source, destination in
                await gate.hold()
                try await MeetingPlaybackAudio.encode(source: source, destination: destination)
            })
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: store, makeEnhancementRunner: { _ in IdleEnhancementRunner() },
            makeSession: { _, _, _ in ScriptedMeetingSession(archivesSystem: true) })
        await coordinator.startWithConsentForTesting()
        let stopping = Task { await coordinator.stop() }
        await gate.waitUntilHeld()

        let relaunchedStore = MeetingStore(rootURL: root)
        let relaunched = makeTestMeetingCoordinator(
            root: root, store: relaunchedStore, makeEnhancementRunner: { _ in IdleEnhancementRunner() },
            makeSession: { _, _, _ in ScriptedMeetingSession() })
        await relaunched.load()
        await relaunched.waitForEnhancementsForTesting()
        let recovered = try #require(relaunchedStore.entries.first)

        #expect(recovered.state == .completed)
        #expect(recovered.primaryTranscriptionComplete == true)
        #expect(recovered.segments.map(\.text) == ["final words"])
        #expect(recovered.enhancement == .pending)
        #expect(recovered.playbackPendingSources == nil)

        await gate.release()
        await stopping.value
    }

    private func lostLanes() throws -> MeetingResult {
        MeetingResult(
            state: .partial, durationSeconds: 90,
            segments: [try segment("before the devices vanished")],
            sourceFailures: [
                .system: EngineFailure(
                    module: .audioInput, kind: .recoverable, code: "meeting-system-capture-ended", message: "ended")
            ],
            laneOutcomes: [.system: .truncated, .microphone: .off])
    }

    private func expectSavedOnce(_ coordinator: MeetingCoordinator, root: URL, appState: AppState) async throws {
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.canStartMeeting })
        await settleMainActor()
        #expect(coordinator.canStartMeeting)
        #expect(!coordinator.isActive)
        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()
        let saved = try #require(relaunched.entries.first)
        #expect(saved.state == .partial)
        #expect(saved.durationSeconds == 90)
        #expect(saved.segments.map(\.text) == ["before the devices vanished"])
        #expect(saved.laneOutcomes?[.system] == .truncated)
        let lease = try await appState.acquireMeetingCaptureLease()
        await lease.release()
    }

    @Test("a live meeting the engine ends is saved and frees capture")
    func engineEndedLiveMeetingSettles() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: MeetingStore(rootURL: root)
        ) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()

        session.end(with: try lostLanes())

        try await expectSavedOnce(coordinator, root: root, appState: appState)
    }

    @Test("a live meeting the engine ends during startup is saved, not revived", arguments: [true, false])
    func engineEndedStartupSettles(startThrows: Bool) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let session = ScriptedMeetingSession(holdsStart: true)
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            session
        }
        let starting = Task { await coordinator.startWithConsentForTesting() }
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .preparing })

        session.end(with: try lostLanes())
        #expect(await waitForObserved(within: .seconds(5)) { store.entries.first?.state == .partial })
        session.releaseStart(
            throwing: startThrows
                ? EngineFailure(
                    module: .session, kind: .recoverable, code: "meeting-start-cancelled", message: "interrupted")
                : nil)
        await starting.value

        try await expectSavedOnce(coordinator, root: root, appState: appState)
    }

    enum SetupLoss: CaseIterable { case afterStartReturns, whileStartReturns, beforeStartReturns }

    @Test(
        "a meeting that loses every input during setup is saved without ever recording",
        arguments: SetupLoss.allCases, [MeetingState.partial, .failed])
    func inputsLostDuringSetupNeverRecord(loss: SetupLoss, outcome: MeetingState) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = WidgetCardCenter.shared
        defer { errors.clearOnPreflightPass() }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let session = ScriptedMeetingSession(holdsStart: true, announcesRecording: false)
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            session
        }
        var announced = 0
        coordinator.onMeetingStarted = { announced += 1 }
        let starting = Task { await coordinator.startWithConsentForTesting() }
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .preparing })
        let result = MeetingResult(
            state: outcome, durationSeconds: 1, segments: [try segment("before the inputs were lost")],
            sourceFailures: [
                .system: EngineFailure(
                    module: .audioInput, kind: .recoverable, code: "meeting-system-capture-ended",
                    message: "private engine details")
            ])
        let settledState = MeetingCoordinator.state(for: outcome)

        switch loss {
        case .afterStartReturns: break
        case .whileStartReturns:
            session.emit(.stateChanged(.stopping))
            session.emit(.stateChanged(.transcribing))
            #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .transcribing })
        case .beforeStartReturns:
            session.end(with: result)
            #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == settledState })
        }
        session.releaseStart()
        await starting.value
        await settleMainActor()
        #expect(coordinator.state != .recording)
        #expect(announced == 0)

        if loss != .beforeStartReturns {
            session.end(with: result, announcing: loss == .afterStartReturns ? [.stopping, .transcribing] : [])
        }
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.canStartMeeting })
        #expect(coordinator.state == settledState)
        #expect(announced == 0)
        #expect(!appState.isMeetingCaptureLeased)
        #expect(store.entries.map(\.state) == [outcome])
        #expect(store.entries.first?.segments.map(\.text) == ["before the inputs were lost"])
        let error = try #require(errors.errorCard)
        #expect(error.title == (outcome == .partial ? "Meeting recording ended early" : "Meeting recording failed"))
        #expect(error.detail == "Viky couldn’t record all of the Mac audio.")
        #expect(error.raw.contains("private engine details") == false)
    }

    @Test("a requested Stop keeps a partial meeting without posting an unexpected end")
    func ordinaryStopWithPartialResult() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = WidgetCardCenter.shared
        defer { errors.clearOnPreflightPass() }
        let session = ScriptedMeetingSession(holdsStop: true)
        let coordinator = makeTestMeetingCoordinator(root: root, store: MeetingStore(rootURL: root)) { _, _, _ in
            session
        }
        let result = try lostLanes()
        await coordinator.startWithConsentForTesting()
        let stopping = Task { await coordinator.stop() }
        await session.waitUntilStopEntered()
        session.end(with: result)
        session.releaseStop()
        await stopping.value

        #expect(coordinator.store.entries.first?.state == .partial)
        #expect(errors.errorCard == nil)
    }

    @Test(
        "a recording event that arrives after Stop, Cancel or quit is ignored",
        arguments: ["stop", "cancel", "quit"])
    func staleRecordingEventIsIgnored(action: String) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ScriptedMeetingSession(holdsStop: true, announcesRecording: false)
        let coordinator = makeTestMeetingCoordinator(root: root, store: MeetingStore(rootURL: root)) { _, _, _ in
            session
        }
        var announced = 0
        coordinator.onMeetingStarted = { announced += 1 }
        await coordinator.startWithConsentForTesting()
        let ending = Task {
            switch action {
            case "stop": await coordinator.stop()
            case "cancel": await coordinator.cancel()
            default: await coordinator.prepareForQuit()
            }
        }
        if action == "cancel" { await ending.value } else { await session.waitUntilStopEntered() }

        session.emit(.stateChanged(.recording))
        await settleMainActor()
        #expect(coordinator.state != .recording)
        #expect(announced == 0)

        session.releaseStop()
        await ending.value
        #expect(coordinator.canStartMeeting)
        #expect(announced == 0)
    }

    enum StartStage: CaseIterable { case writing, setup }

    @Test(
        "quit before capture begins never starts it and leaves nothing behind",
        arguments: StartStage.allCases, [true, false])
    func quitBeforeCaptureHandoff(stage: StartStage, quitTimesOut: Bool) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let writer = SlowWriter()
        let store = MeetingStore(rootURL: root, writer: writer)
        let session = ScriptedMeetingSession(holdsEvents: stage == .setup)
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            session
        }
        if stage == .writing { await writer.hold.arm() }
        let starting = Task { await coordinator.startWithConsentForTesting() }
        if stage == .writing { await writer.hold.waitUntilHeld() } else { await session.waitUntilEventsEntered() }

        let quitting = Task {
            await coordinator.prepareForQuit(deadline: quitTimesOut ? .milliseconds(10) : .seconds(5))
        }
        if quitTimesOut { await quitting.value } else { await settleMainActor() }
        if stage == .writing { await writer.hold.release() } else { session.releaseEvents() }
        await quitting.value
        if quitTimesOut { await starting.value }

        #expect(!session.captureStarted)
        #expect(store.entries.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        await starting.value
        #expect(!session.captureStarted)
        #expect(!coordinator.isActive)
        #expect(coordinator.canStartMeeting)
        let lease = try await appState.acquireMeetingCaptureLease()
        await lease.release()
    }

    @Test("a start that fails keeps its error when the engine also reports an end")
    func failedStartOwnsItsResult() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let session = ScriptedMeetingSession(holdsStart: true)
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        let starting = Task { await coordinator.startWithConsentForTesting() }
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .preparing })

        session.end(with: MeetingResult(state: .failed, durationSeconds: 0, segments: []), announcing: [])
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .failed })
        await settleMainActor()
        session.releaseStart(
            throwing: EngineFailure(module: .stt, kind: .fatal, code: "stt-missing", message: "model is missing"))
        await starting.value

        #expect(store.entries.first?.state == .failed)
        #expect(store.entries.first?.errorMessage == coordinator.lastError)
        #expect(coordinator.lastError?.contains("model is missing") == true)
        #expect(coordinator.canStartMeeting)
    }

    @Test("Stop, Cancel or quit racing an engine end saves one result", arguments: ["stop", "cancel", "quit"])
    func engineEndRacesUser(action: String) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: MeetingStore(rootURL: root)
        ) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()

        session.end(with: try lostLanes())
        switch action {
        case "stop": await coordinator.stop()
        case "cancel": await coordinator.cancel()
        default: await coordinator.prepareForQuit()
        }

        try await expectSavedOnce(coordinator, root: root, appState: appState)
    }

    @Test("quit between an engine end and its result still saves the result")
    func quitBeforeTheFinalResultArrives() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: MeetingStore(rootURL: root)
        ) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        session.endWithoutFinishing(try lostLanes())
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .partial })

        await coordinator.prepareForQuit()

        try await expectSavedOnce(coordinator, root: root, appState: appState)
    }

    @Test("an end reported while a stopped meeting releases capture does not settle it again")
    func lateEndDuringLeaseRelease() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let session = ScriptedMeetingSession(holdsStop: true)
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: MeetingStore(rootURL: root)
        ) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        let result = try lostLanes()
        let stopping = Task { await coordinator.stop() }
        await session.waitUntilStopEntered()
        session.endWithoutFinishing(result)
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .partial })
        session.emit(.stateChanged(.stopping))
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .stopping })
        withObservationTracking {
            _ = coordinator.state
        } onChange: {
            Task { @MainActor in coordinator.handleForTesting(.finished(result)) }
        }
        session.releaseStop()
        await stopping.value

        try await expectSavedOnce(coordinator, root: root, appState: appState)
    }

    @Test("stopping or quitting during Retry leaves the saved meeting as it was", arguments: ["stop", "quit"])
    func interruptedReplayKeepsTheMeeting(action: String) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await interruptedMeeting(in: store)
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        let retrying = Task { await coordinator.retry(entry) }
        await session.waitUntilReplayEntered()

        if action == "stop" {
            await coordinator.stop()
        } else {
            await coordinator.prepareForQuit(deadline: .seconds(5))
        }
        await retrying.value

        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()
        let saved = try #require(relaunched.entries.first)
        #expect(saved.state == .partial)
        #expect(saved.durationSeconds == 1_800)
        #expect(saved.laneOutcomes == entry.laneOutcomes)
        #expect(saved.errorMessage == entry.errorMessage)
        #expect(saved.enhancement == .unsupported)
        #expect(saved.segments == entry.segments)
        #expect(saved.hasRecoveryAudio)
        #expect(coordinator.canStartMeeting)
    }

    private func completeMeetingWithSilentSystem(in store: MeetingStore) async throws -> MeetingEntry {
        let begun = try await store.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            processing: MeetingProcessingSnapshot(
                speakerLabels: false, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "test-model",
                summaryModelID: "test-summary"))
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: begun.id, source: .microphone))
        var entry = try await store.finish(
            begun,
            result: MeetingResult(
                state: .partial, durationSeconds: 1_800,
                segments: [try segment("we met in person", source: .microphone, to: 1)],
                sourceFailures: [.system: Self.silentSystem],
                archiveContainsFrames: [.microphone: true],
                laneOutcomes: [.system: .empty, .microphone: .captured]))
        entry.enhancement = .failed
        try await store.persist(entry)
        #expect(entry.primaryTranscriptionComplete == true)
        return entry
    }

    private func expectUnchanged(_ entry: MeetingEntry, root: URL) async throws {
        let relaunched = MeetingStore(rootURL: root)
        await relaunched.load()
        let saved = try #require(relaunched.entries.first)
        #expect(saved.primaryTranscriptionComplete == true)
        #expect(saved.state == entry.state)
        #expect(saved.durationSeconds == entry.durationSeconds)
        #expect(saved.segments == entry.segments)
        #expect(saved.enhancement == entry.enhancement)
        #expect(saved.hasRecoveryAudio == entry.hasRecoveryAudio)
    }

    @Test("Retry that cannot create its session leaves the saved meeting complete")
    func throwingReplayFactoryKeepsTheMeeting() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await completeMeetingWithSilentSystem(in: store)
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in
            throw EngineFailure(module: .stt, kind: .fatal, code: "stt-missing", message: "model is missing")
        }

        await coordinator.retry(entry)

        try await expectUnchanged(entry, root: root)
        #expect(coordinator.lastError?.contains("model is missing") == true)
        #expect(coordinator.canStartMeeting)
    }

    enum ReplayStage: CaseIterable { case writing, setup, replaying }

    @Test(
        "Stop or quit at any point of Retry leaves the saved meeting complete",
        arguments: ReplayStage.allCases, ["stop", "quit"])
    func cancelledReplayNeverDemotesTheMeeting(stage: ReplayStage, action: String) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = SlowWriter()
        let store = MeetingStore(rootURL: root, writer: writer)
        let entry = try await completeMeetingWithSilentSystem(in: store)
        let session = ScriptedMeetingSession(holdsEvents: stage == .setup)
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        if stage == .writing { await writer.hold.arm() }
        let retrying = Task { await coordinator.retry(entry) }
        switch stage {
        case .writing: await settleMainActor()
        case .setup: await session.waitUntilEventsEntered()
        case .replaying: await session.waitUntilReplayEntered()
        }

        let ending = Task {
            if action == "stop" {
                await coordinator.stop()
            } else {
                await coordinator.prepareForQuit(deadline: .milliseconds(50))
            }
        }
        if action == "quit" { await ending.value } else { await settleMainActor() }
        try await expectUnchanged(entry, root: root)

        if stage == .writing { await writer.hold.release() }
        session.releaseEvents()
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.canStartMeeting })
        if stage == .setup { #expect(!session.replayStarted) }
        try await expectUnchanged(entry, root: root)
        if coordinator.canStartMeeting {
            await ending.value
            await retrying.value
        }
    }

    @Test("a meeting being retried starts no label pass or summary until Retry ends")
    func replayHoldsBackgroundWork() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await completeMeetingWithSilentSystem(in: store)
        let session = ScriptedMeetingSession()
        let current = Mutex(session)
        var summarized = 0
        let coordinator = MeetingCoordinator(
            appState: AppState(), store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting, makeEnhancementRunner: { _ in IdleEnhancementRunner() },
            makeSession: { _, _, _ in current.withLock { $0 } }, resolveLabelling: { _ in nil },
            summaryRunner: MeetingSummaryRunner(
                isInstalled: { _ in true }, waitUntilInstalled: { _ in },
                generate: { _, _, _ in
                    summarized += 1
                    return "summary"
                }, names: { [:] }))
        let retrying = Task { await coordinator.retry(entry) }
        await session.waitUntilReplayEntered()

        await coordinator.retryEnhancement(entry)
        coordinator.summaries.retry(entry.id)
        await settleMainActor()
        #expect(store.entries.first?.enhancement == .failed)
        #expect(coordinator.enhancementProgress.isEmpty)
        #expect(!coordinator.summaries.isQueued(entry.id))
        #expect(summarized == 0)

        await coordinator.stop()
        await retrying.value
        await coordinator.summaries.waitForIdleForTesting()
        #expect(summarized == 1)

        let again = ScriptedMeetingSession()
        current.withLock { $0 = again }
        let retryingAgain = Task { await coordinator.retry(entry) }
        await again.waitUntilReplayEntered()
        coordinator.summaries.enqueue(entry.id)
        await coordinator.stop()
        await retryingAgain.value
        await coordinator.summaries.waitForIdleForTesting()
        #expect(summarized == 1)
        await coordinator.retryEnhancement(entry)
        #expect(store.entries.first?.enhancement == .pending)
        await coordinator.waitForEnhancementsForTesting()
    }

    @Test("Retry never takes the widget away from a live or paused dictation", arguments: [false, true])
    func replayKeepsDictationControls(paused: Bool) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        let app = widget.appState
        let store = MeetingStore(rootURL: root)
        let entry = try await interruptedMeeting(in: store)
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(root: root, appState: app, store: store) { _, _, _ in session }
        app.configureMeetingCoordinator(coordinator)
        app.startRecording()
        await widget.settle()
        let id = try #require(app.activeTake?.id)
        if paused { #expect(app.pauseTake(id)) }
        let retrying = Task { await coordinator.retry(entry) }
        await session.waitUntilReplayEntered()
        widget.controller.render()
        await widget.settle()
        let action: WidgetCommand = paused ? .resume(id) : .pause(id)
        #expect(WidgetCommand.available(in: app) == [action, .mute(id, muted: false), .stop(id), .cancel(id)])
        #expect(widget.interaction.toolTip?.contains(action.title) == true)
        #expect(widget.interaction.toolTip?.contains("Processing meeting") == false)
        widget.interaction.onPressBegan?()
        widget.interaction.onLeftClick?()
        #expect(app.activeTake?.isPaused == !paused)
        await app.cancelDictation()
        await widget.settle()
        #expect(widget.interaction.toolTip?.contains("Processing meeting") == true)
        await coordinator.stop()
        await retrying.value
    }

    @Test("Retry shows processing while the engine prepares and transcribes")
    func replayPreparationShowsProcessing() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await interruptedMeeting(in: store)
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in session }
        let retrying = Task { await coordinator.retry(entry) }
        await session.waitUntilReplayEntered()

        for (count, state) in [MeetingState.preparing, .transcribing].enumerated() {
            session.emit(.stateChanged(state))
            session.emit(.transcriptSegment(try segment("after \(state)")))
            #expect(await waitForObserved(within: .seconds(5)) { coordinator.segments.count == count + 1 })
            #expect(coordinator.isActive)
            #expect(MeetingUIProjection.isProcessing(coordinator.state))
            #expect(StatusWidgetController.meetingVisualState(for: coordinator.state) == .processing)
            #expect(!coordinator.canStop)
        }

        await coordinator.prepareForQuit()
        await retrying.value
        #expect(!coordinator.isActive)
    }

    @Test("a live capture still shows its own preparing and recording states")
    func capturePreparationStaysStoppable() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ScriptedMeetingSession(announcesRecording: false)
        let coordinator = makeTestMeetingCoordinator(root: root, store: MeetingStore(rootURL: root)) { _, _, _ in
            session
        }
        var announced = 0
        coordinator.onMeetingStarted = { announced += 1 }
        await coordinator.startWithConsentForTesting()

        session.emit(.stateChanged(.preparing))
        await settleMainActor()
        #expect(coordinator.state == .preparing)
        #expect(coordinator.canStop)
        #expect(announced == 0)
        session.emit(.stateChanged(.recording))
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })
        #expect(coordinator.canStop)
        session.emit(.stateChanged(.recording))
        await settleMainActor()
        #expect(announced == 1)
        await coordinator.stop()
    }

    @Test("two Retry actions for one meeting replay it once")
    func concurrentRetriesReplayOnce() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await interruptedMeeting(in: store)
        let sessions = Mutex(0)
        let coordinator = makeTestMeetingCoordinator(root: root, store: store) { _, _, _ in
            sessions.withLock { $0 += 1 }
            return ScriptedMeetingSession(replayText: "replayed words")
        }

        async let first: Void = coordinator.retry(entry)
        async let second: Void = coordinator.retry(entry)
        _ = await (first, second)

        #expect(sessions.withLock { $0 } == 1)
        #expect(store.entries.first?.segments.map(\.text) == ["replayed words"])
        #expect(coordinator.canStartMeeting)
    }

    @Test("a lane that stayed silent does not withhold the summary of the lane that spoke")
    func silentLaneKeepsThePrimaryTranscriptComplete() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))

        let settled = try await store.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 30,
                segments: [try segment("we met in person", source: .microphone)],
                sourceFailures: [.system: Self.silentSystem],
                laneOutcomes: [.system: .empty, .microphone: .captured]))

        #expect(settled.state == .partial)
        #expect(settled.primaryTranscriptionComplete == true)
        #expect(MeetingSummaryScheduler.transcriptSettled(settled))
    }

    @Test(
        "lost speech or a wholly silent meeting still leaves the primary transcript incomplete",
        arguments: [MeetingLaneOutcome.truncated, .empty])
    func lostSpeechLeavesThePrimaryTranscriptIncomplete(microphone: MeetingLaneOutcome) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))

        let settled = try await store.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 30,
                segments: [try segment("the first half", source: .microphone)],
                sourceFailures: [
                    .system: Self.silentSystem,
                    .microphone: EngineFailure(
                        module: .stt, kind: .recoverable, code: "meeting-stt-failed", message: "STT failed"),
                ],
                laneOutcomes: [.system: .empty, .microphone: microphone]))

        #expect(settled.primaryTranscriptionComplete == false)
    }

    @Test(
        "a source that failed before any sound arrived leaves the primary transcript incomplete",
        arguments: [
            "meeting-source-no-audio-frames", "meeting-system-audio-start-failed", "meeting-process-tap-silent",
            "meeting-system-capture-ended",
        ])
    func failedSourceWithoutSamplesStaysIncomplete(code: String) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))

        let settled = try await store.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 30,
                segments: [try segment("only my side", source: .microphone)],
                sourceFailures: [
                    .system: EngineFailure(module: .audioInput, kind: .recoverable, code: code, message: code)
                ],
                laneOutcomes: [.system: .empty, .microphone: .captured]))

        #expect(settled.primaryTranscriptionComplete == false)
        #expect(!MeetingSummaryScheduler.transcriptSettled(settled))
    }

    @Test("a full disk at launch still lists the recovered meeting")
    func failedRecoveryWriteKeepsTheMeetingListed() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.segments = [try segment("still readable", to: 1)]
        try await store.persist(entry)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))

        let relaunched = MeetingStore(rootURL: root, writer: FullDiskWriter())
        await relaunched.load()

        let listed = try #require(relaunched.entries.first)
        #expect(listed.segments.map(\.text) == ["still readable"])
        #expect(listed.state == .partial)
        #expect(listed.hasSystemAudio)
        #expect(relaunched.loadIssues.count == 1)
    }
}

private struct FullDiskWriter: MeetingFileWriting {
    func write(_ data: Data, to url: URL) async throws { throw CocoaError(.fileWriteOutOfSpace) }
}

private struct SlowWriter: MeetingFileWriting {
    let hold = WriteHold()
    func write(_ data: Data, to url: URL) async throws {
        await hold.pass()
        try await AtomicMeetingFileWriter().write(data, to: url)
    }
}

private actor WriteHold {
    private var gate: EncodingHold?

    func arm() { gate = EncodingHold() }
    func pass() async { await gate?.hold() }
    func waitUntilHeld() async { await gate?.waitUntilHeld() }
    func release() async { await gate?.release() }
}

private actor EncodingHold {
    private var held = false
    private var released = false
    private var heldWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func hold() async {
        held = true
        heldWaiter?.resume()
        heldWaiter = nil
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilHeld() async {
        if held { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

@MainActor
private final class IdleEnhancementRunner: MeetingEnhancementRunning {
    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry { entry }
}
