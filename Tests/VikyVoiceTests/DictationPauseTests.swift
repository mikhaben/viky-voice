import CoreAudio
import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

private let beforePause: Float = 0.1
private let whilePaused: Float = 0.9
private let afterResume: Float = 0.2
private let samplesPerMillisecond = 16
private let tapBuffer = 1_600

@Suite("Dictation pause", .serialized, IsolatedSettings())
@MainActor
struct DictationPauseTests {
    @Test("Bluetooth-like settling samples delay readiness but reach STT and saved audio")
    func settlingSamplesDoNotEatTheFirstWord() async throws {
        let fixture = try await PauseFixture(.rust, simulatesBluetooth: true)
        defer { fixture.tearDown() }
        let take = try #require(fixture.appState.startRecording())
        #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.microphoneState == .ready })
        fixture.speak(0, milliseconds: 100)
        #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.captureHearing != .nothing })
        #expect(fixture.appState.presentationState == .starting)

        let settlingNoise: Float = 0.00005
        fixture.speak(settlingNoise, milliseconds: 100)
        #expect(
            await waitForObserved(within: .seconds(2)) {
                abs(fixture.appState.currentMicrophoneLevelDB - 20 * log10(settlingNoise)) < 0.5
            })
        #expect(fixture.appState.presentationState == .starting)

        let firstWord: Float = 0.02
        fixture.speak(firstWord, milliseconds: 100)
        #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.presentationState == .recording })
        fixture.speak(0.1, milliseconds: 200)
        await fixture.waitForSession(buffers: 5)
        #expect(fixture.appState.stopTake(take))
        await fixture.settle()

        let opening =
            Array(repeating: Float(0), count: tapBuffer)
            + Array(repeating: settlingNoise, count: tapBuffer)
            + Array(repeating: firstWord, count: tapBuffer)
        #expect(fixture.heard.samples.starts(with: opening))
        #expect(fixture.saved.samples.starts(with: opening))
    }

    @Test(
        "mute rejects microphone samples across pause changes in both transcription modes",
        arguments: DictationRuntime.allCases, [false, true])
    func mutedAudioNeverLeaves(runtime: DictationRuntime, streaming: Bool) async throws {
        let fixture = try await PauseFixture(runtime, streaming: streaming)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        fixture.speak(beforePause, milliseconds: 1_000)
        fixture.appState.toggleRecordingMicMute()
        #expect(fixture.appState.isRecordingMicMuted)
        #expect(fixture.appState.activeTake?.isPaused == false)
        fixture.speak(whilePaused, milliseconds: 200)

        #expect(fixture.appState.pauseTake(take.id))
        #expect(fixture.appState.resumeTake(take.id))
        #expect(fixture.appState.isRecordingMicMuted)
        fixture.speak(whilePaused, milliseconds: 200)
        #expect(fixture.appState.pauseTake(take.id))
        fixture.appState.toggleRecordingMicMute()
        #expect(fixture.appState.activeTake?.isPaused == true)
        fixture.speak(whilePaused, milliseconds: 200)
        #expect(fixture.appState.resumeTake(take.id))
        #expect(!fixture.appState.isRecordingMicMuted)

        fixture.speak(afterResume, milliseconds: 1_000)
        await fixture.waitForSession(buffers: 21)
        #expect(fixture.appState.stopTake(take.id))
        await fixture.settle()

        for samples in [fixture.heard.samples, fixture.saved.samples] {
            #expect(samples.contains(beforePause))
            #expect(samples.contains(afterResume))
            #expect(!samples.contains(whilePaused))
        }
        #expect(fixture.sessionsStarted == 1)
    }

    @Test(
        "audio spoken while paused reaches neither the provider nor the saved recording",
        arguments: DictationRuntime.allCases, [false, true])
    func pausedAudioNeverLeaves(runtime: DictationRuntime, streaming: Bool) async throws {
        let fixture = try await PauseFixture(runtime, streaming: streaming)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        fixture.speak(beforePause, milliseconds: 950)
        #expect(fixture.appState.pauseTake(take.id))
        #expect(fixture.appState.activeTake?.isPaused == true)
        #expect(fixture.appState.currentMicrophoneLevelDB == AudioLevelMath.unmeteredPeakLevel)
        fixture.speak(whilePaused, milliseconds: 870)
        #expect(fixture.appState.resumeTake(take.id))
        #expect(fixture.appState.activeTake?.isPaused == false)
        #expect(fixture.appState.activeTake?.id == take.id)
        fixture.speak(afterResume, milliseconds: 1_080)
        await fixture.waitForSession(buffers: 22)
        #expect(fixture.appState.stopTake(take.id))
        await fixture.settle()

        for samples in [fixture.heard.samples, fixture.saved.samples] {
            #expect(samples.contains(whilePaused) == false)
            #expect((-1...0).contains(samples.count { $0 == beforePause } - 1_050 * samplesPerMillisecond))
            #expect((-1...0).contains(samples.count { $0 == afterResume } - 1_080 * samplesPerMillisecond))
        }
        #expect(fixture.store.recordings.map(\.transcript) == ["hello"])
        #expect(fixture.sessionsStarted == 1)
    }

    @Test("Stop while paused transcribes what was recorded before the pause", arguments: DictationRuntime.allCases)
    func stopWhilePaused(runtime: DictationRuntime) async throws {
        let fixture = try await PauseFixture(runtime)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        fixture.speak(beforePause, milliseconds: 1_000)
        await fixture.waitForSession(buffers: 11)
        #expect(fixture.appState.pauseTake(take.id))
        fixture.speak(whilePaused, milliseconds: 500)
        #expect(fixture.appState.stopTake(take.id))
        await fixture.settle()

        #expect(fixture.heard.samples == Array(repeating: beforePause, count: 11 * tapBuffer))
        #expect(fixture.saved.samples == fixture.heard.samples)
        #expect(fixture.store.recordings.map(\.transcript) == ["hello"])
        #expect(fixture.appState.lastCancelledTakeID == nil)
    }

    @Test("Cancel while paused discards the take and frees the microphone", arguments: DictationRuntime.allCases)
    func cancelWhilePaused(runtime: DictationRuntime) async throws {
        let fixture = try await PauseFixture(runtime)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        fixture.speak(beforePause, milliseconds: 1_000)
        #expect(fixture.appState.pauseTake(take.id))
        await #expect(throws: MeetingCaptureLeaseError.dictationActive) {
            _ = try await fixture.appState.acquireMeetingCaptureLease()
        }
        #expect(fixture.appState.cancelTake(take.id))
        #expect(fixture.appState.captureState == .idle)
        #expect(fixture.appState.activeTake == nil)
        #expect(fixture.appState.lastCancelledTakeID == take.id)
        await fixture.settle()

        #expect(fixture.heard.samples.isEmpty)
        #expect(fixture.saved.samples.isEmpty)
        #expect(fixture.store.recordings.isEmpty)
        let lease = try await fixture.appState.acquireMeetingCaptureLease()
        await lease.release()
    }

    @Test(
        "controls held over from another take, or pressed too early, do nothing",
        arguments: DictationRuntime.allCases)
    func staleControls(runtime: DictationRuntime) async throws {
        let fixture = try await PauseFixture(runtime)
        defer { fixture.tearDown() }
        fixture.appState.startRecording()
        let starting = try #require(fixture.appState.activeTake)
        #expect(fixture.appState.pauseTake(starting.id) == false)
        #expect(fixture.appState.cancelTake(starting.id))
        await fixture.settle()

        let take = try await fixture.startTake()
        #expect(fixture.appState.resumeTake(take.id) == false)
        #expect(fixture.appState.pauseTake(starting.id) == false)
        #expect(fixture.appState.pauseTake(take.id))
        #expect(fixture.appState.pauseTake(take.id) == false)
        #expect(fixture.appState.resumeTake(starting.id) == false)
        #expect(fixture.appState.stopTake(starting.id) == false)
        #expect(fixture.appState.cancelTake(starting.id) == false)
        #expect(fixture.appState.activeTake?.id == take.id)
        #expect(fixture.appState.activeTake?.isPaused == true)
        #expect(fixture.appState.lastCancelledTakeID == starting.id)
        #expect(fixture.appState.cancelTake(take.id))
        await fixture.settle()
    }

    @Test(
        "quit and sleep keep a paused take's audio, and pausing Viky discards it",
        arguments: DictationRuntime.allCases, Interruption.allCases)
    func interruptedWhilePaused(runtime: DictationRuntime, interruption: Interruption) async throws {
        let fixture = try await PauseFixture(runtime)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        fixture.speak(beforePause, milliseconds: 1_000)
        await fixture.waitForSession(buffers: 11)
        #expect(fixture.appState.pauseTake(take.id))
        fixture.speak(whilePaused, milliseconds: 500)
        switch interruption {
        case .quit:
            await fixture.appState.salvageActiveRecordingForQuit()
            await fixture.appState.settleInFlightDelivery()
        case .sleep: await fixture.appState.handleSystemSleep()
        case .vikyPause: fixture.appState.togglePause()
        }
        await fixture.settle()

        let keepsAudio = interruption != .vikyPause
        #expect(fixture.saved.samples == Array(repeating: beforePause, count: keepsAudio ? 11 * tapBuffer : 0))
        #expect(fixture.store.recordings.count == (keepsAudio ? 1 : 0))
        #expect(fixture.heard.samples.contains(whilePaused) == false)
        #expect(fixture.appState.lastCancelledTakeID == nil)
        #expect(fixture.appState.activeTake == nil)
    }

    enum Interruption: CaseIterable { case quit, sleep, vikyPause }

    @Test("a paused take never reaches its length limit and continues counting after resume")
    func pauseStopsTheLengthLimit() async throws {
        let sleeps = ParkedSleeps()
        defer { sleeps.releaseAll() }
        let fixture = try await PauseFixture(longTakeSleep: { try await sleeps.sleep($0) })
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        #expect(await waitForObserved(within: .seconds(2)) { sleeps.requested.count == 1 })
        sleeps.releaseAll()
        #expect(await waitForObserved(within: .seconds(2)) { sleeps.requested.count == 2 })
        sleeps.releaseAll()
        #expect(await waitForObserved(within: .seconds(2)) { sleeps.requested.count == 3 })
        let stopsAt = try #require(fixture.appState.timedTake?.stopsAt)

        fixture.speak(beforePause, milliseconds: 1_000)
        await fixture.waitForSession(buffers: 11)
        #expect(fixture.appState.pauseTake(take.id))
        sleeps.releaseAll()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fixture.appState.captureState == .recording)
        #expect(fixture.appState.timedTake?.isPaused == true)
        #expect(fixture.appState.resumeTake(take.id))
        #expect(await waitForObserved(within: .seconds(2)) { sleeps.requested.count == 4 })

        let shifted = try #require(fixture.appState.timedTake?.stopsAt)
        #expect(shifted.timeIntervalSince(stopsAt) >= 0.2)
        #expect(try #require(sleeps.requested.last) > AppState.maximumTakeDuration - .seconds(5))
        sleeps.releaseAll()
        #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.activeTake == nil })
        await fixture.settle()
        #expect(fixture.store.recordings.map(\.transcript) == ["hello"])
    }

    @Test("a long pause does not inflate the length used for the transcription deadline")
    func deadlineIgnoresPausedTime() async throws {
        var lengths: [Double] = []
        let fixture = try await PauseFixture(terminalDeadline: {
            lengths.append($1)
            return .seconds(5)
        })
        defer { fixture.tearDown() }
        let started = ContinuousClock.now
        let take = try await fixture.startTake()
        #expect(fixture.appState.pauseTake(take.id))
        try await Task.sleep(for: .milliseconds(600))
        #expect(fixture.appState.resumeTake(take.id))
        #expect(fixture.appState.stopTake(take.id))
        await fixture.settle()
        let length = try #require(lengths.first)
        #expect(length <= (ContinuousClock.now - started) / .seconds(1) - 0.6)
    }

    @Test("only the newest processing take can be cancelled, by its own id")
    func cancelProcessing() async throws {
        let fixture = try await PauseFixture(answers: false)
        defer { fixture.tearDown() }
        let first = try await fixture.startTake()
        fixture.speak(beforePause, milliseconds: 1_000)
        #expect(fixture.appState.processingTakeID == nil)
        #expect(fixture.appState.stopTake(first.id))
        #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.processingTakeID == first.id })

        let second = try await fixture.startTake()
        #expect(fixture.appState.processingTakeID == nil)
        #expect(fixture.appState.cancelProcessingTake(first.id) == false)
        let center = LiveTranscriptCenter.shared
        defer { center.endTakeNow() }
        center.ingest(partialText: "cancelled text", state: .preview)
        fixture.speak(beforePause, milliseconds: 1_000)
        #expect(fixture.appState.stopTake(second.id))
        #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.processingTakeID == second.id })
        #expect(fixture.appState.cancelProcessingTake(first.id) == false)
        #expect(fixture.appState.lastCancelledTakeID == nil)
        #expect(fixture.appState.cancelProcessingTake(second.id))
        #expect(!center.isActive)
        center.ingest(partialText: "late cancelled text", state: .preview)
        #expect(!center.isActive)
        center.beginTake()
        center.ingest(partialText: "new text", state: .preview)
        #expect(fixture.appState.lastCancelledTakeID == second.id)
        #expect(fixture.appState.processingTakeID == first.id)
        await fixture.appState.cancelDictation()
        #expect(fixture.appState.lastCancelledTakeID == first.id)
        #expect(center.text == "new text")
        #expect(fixture.appState.processingTakeID == nil)
        await fixture.settle()
        #expect(fixture.store.recordings.count == 2)
    }

    @Test("a take resumed in another app still delivers where it started")
    func resumeKeepsDeliveryTarget() async throws {
        let frontmost = Mutex("Editor")
        let fixture = try await PauseFixture(origin: { DeliveryOrigin(pid: 4_242, name: frontmost.withLock { $0 }) })
        defer { fixture.tearDown() }
        fixture.router.claim(clientLabel: "test", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        let take = try await fixture.startTake()
        fixture.speak(beforePause, milliseconds: 1_000)
        #expect(fixture.appState.pauseTake(take.id))
        frontmost.withLock { $0 = "Browser" }
        #expect(fixture.appState.resumeTake(take.id))
        #expect(fixture.appState.stopTake(take.id))
        await fixture.settle()
        #expect(fixture.router.queued.map(\.originApp) == ["Editor"])
    }
}

@Suite("Hold key ownership", .serialized, IsolatedSettings())
@MainActor
struct HoldKeyOwnershipTests {
    private func hotkey(
        _ appState: AppState, mode: @escaping () -> HotkeyMode = { .hold }
    ) -> HotkeyController {
        HotkeyController(
            modeProvider: mode, isRecording: { appState.captureState == .recording },
            onStart: { appState.startRecording() }, onStop: { appState.beginDeliveryForTesting() },
            onReleaseHold: { appState.releaseHold(of: $0) },
            onToggleListening: {}, onCancel: {}, onTogglePause: {}, onOpenMainWindow: {},
            registersShortcuts: false)
    }

    @Test("a press rejected while Viky is paused cannot stop a take started before its release")
    func rejectedPress() async throws {
        let fixture = try await PauseFixture()
        defer { fixture.tearDown() }
        let hotkey = hotkey(fixture.appState)
        fixture.appState.togglePause()
        hotkey.handleKeyDown()
        #expect(fixture.appState.activeTake == nil)
        fixture.appState.togglePause()
        let take = try await fixture.startTake()
        hotkey.handleKeyDown()
        hotkey.handleKeyUp()
        #expect(fixture.appState.activeTake?.id == take.id)
        fixture.appState.cancelTake(take.id)
        await fixture.settle()
    }

    @Test("a press waiting for the previous take to close loses its release to a newer start")
    func supersededPress() async throws {
        let fixture = try await PauseFixture()
        defer { fixture.tearDown() }
        let hotkey = hotkey(fixture.appState)
        fixture.appState.cancelTake(try await fixture.startTake().id)
        hotkey.handleKeyDown()
        fixture.appState.startRecording()
        hotkey.handleKeyUp()
        let take = try await fixture.startedTake()
        fixture.appState.cancelTake(take.id)
        await fixture.settle()
    }

    @Test("a press waiting for the previous take to close still owns the take it starts", arguments: [true, false])
    func waitingPress(releasedEarly: Bool) async throws {
        let fixture = try await PauseFixture()
        defer { fixture.tearDown() }
        let hotkey = hotkey(fixture.appState)
        fixture.appState.cancelTake(try await fixture.startTake().id)
        hotkey.handleKeyDown()
        if releasedEarly {
            hotkey.handleKeyUp()
            _ = try await fixture.appState.acquireMeetingCaptureLease()
        } else {
            _ = try await fixture.startedTake()
            fixture.speak(beforePause, milliseconds: 1_000)
            hotkey.handleKeyUp()
        }
        #expect(fixture.appState.activeTake == nil)
        await fixture.settle()
        #expect(fixture.store.recordings.count == (releasedEarly ? 0 : 1))
        #expect(fixture.sessionsStarted == (releasedEarly ? 1 : 2))
    }

    @Test("releasing the key finishes its own paused take, even after the mode changed")
    func releaseWhilePaused() async throws {
        let fixture = try await PauseFixture()
        defer { fixture.tearDown() }
        var mode = HotkeyMode.hold
        let hotkey = hotkey(fixture.appState, mode: { mode })
        hotkey.handleKeyDown()
        let take = try await fixture.startedTake()
        fixture.speak(beforePause, milliseconds: 1_000)
        #expect(fixture.appState.pauseTake(take.id))
        mode = .toggle
        hotkey.handleKeyDown()
        #expect(fixture.appState.activeTake?.id == take.id)
        hotkey.handleKeyUp()
        #expect(fixture.appState.activeTake == nil)
        await fixture.settle()
        #expect(fixture.store.recordings.map(\.transcript) == ["hello"])
    }
}

@Suite("Capture pause gate")
struct CapturePauseGateTests {
    private let clock = ManualClock()
    private let ramp = (0..<tapBuffer).map { Float($0) }

    private func gate() -> CapturePauseGate { CapturePauseGate(hostTime: { [clock] in clock.hostTime }) }

    private func isClose(_ samples: [Float]?, to expected: [Range<Int>]) -> Bool {
        let wanted = expected.flatMap { $0.map(Float.init) }
        guard let samples else { return wanted.isEmpty }
        return Set(samples).isSubset(of: Set(wanted)) && wanted.count - samples.count <= 2 * expected.count
            && samples == samples.sorted()
    }

    @Test("one buffer spanning several pauses keeps exactly the audio between them")
    func rapidPauses() {
        let gate = gate()
        let start = clock.hostTime
        for paused in [true, false, true, false] {
            clock.advance(by: .milliseconds(20))
            gate.setPaused(paused)
        }
        clock.advance(by: .milliseconds(20))
        let kept = gate.filter(AudioChunk(samples: ramp, startSample: 100), startingAt: start)
        #expect(isClose(kept?.samples, to: [0..<320, 640..<960, 1_280..<1_600]))
        #expect(kept?.startSample == 100)
    }

    @Test("buffers are judged by when they were captured, however late they arrive")
    func lateBuffers() {
        let gate = gate()
        let beforePause = clock.hostTime
        clock.advance(by: .milliseconds(100))
        gate.setPaused(true)
        let whilePaused = clock.hostTime
        clock.advance(by: .milliseconds(150))
        gate.setPaused(false)
        clock.advance(by: .seconds(10))
        let chunk = AudioChunk(samples: ramp, startSample: 0)
        #expect(isClose(gate.filter(chunk, startingAt: beforePause)?.samples, to: [0..<1_600]))
        #expect(gate.filter(chunk, startingAt: whilePaused) == nil)
        let second = whilePaused + AudioConvertNanosToHostTime(100_000_000)
        #expect(isClose(gate.filter(chunk, startingAt: second)?.samples, to: [800..<1_600]))
        #expect(gate.filter(chunk, startingAt: second + AudioConvertNanosToHostTime(100_000_000)) == chunk)
    }

    @Test("a capture gap across the pause costs no audio on either side")
    func captureGap() {
        let gate = gate()
        let beforeGap = clock.hostTime
        clock.advance(by: .milliseconds(300))
        gate.setPaused(true)
        clock.advance(by: .milliseconds(300))
        gate.setPaused(false)
        clock.advance(by: .milliseconds(300))
        let chunk = AudioChunk(samples: ramp, startSample: 0)
        #expect(gate.filter(chunk, startingAt: beforeGap) == chunk)
        #expect(gate.filter(chunk, startingAt: clock.hostTime) == chunk)
    }

    @Test("a buffer without a capture time is dropped once a pause could have covered it")
    func missingCaptureTime() {
        let gate = gate()
        let chunk = AudioChunk(samples: ramp, startSample: 0)
        #expect(gate.filter(chunk, startingAt: 0) == chunk)
        gate.setPaused(true)
        #expect(gate.filter(chunk, startingAt: 0) == nil)
        clock.advance(by: .milliseconds(500))
        gate.setPaused(false)
        #expect(gate.filter(chunk, startingAt: 0) == nil)
        clock.advance(by: .milliseconds(100))
        #expect(gate.filter(chunk, startingAt: clock.hostTime) == chunk)
        #expect(gate.filter(chunk, startingAt: 0) == chunk)
    }
}

@MainActor
private final class PauseFixture {
    private let clock: ManualClock
    private let microphone: ScriptedMicrophone
    let heard = SampleLog()
    let saved = SampleLog()
    private let metered = Mutex(0)
    private var pending: [Float] = []
    private var pendingStart: UInt64 = 0
    let router = DictationRouter()
    private(set) var sessionsStarted = 0
    private(set) var appState: AppState!
    private let isolated = IsolatedStore()
    private let settings = SettingsScratch()

    var store: Store { isolated.store }

    init(
        _ runtime: DictationRuntime = .swift, streaming: Bool = false, answers: Bool = true,
        simulatesBluetooth: Bool = false,
        origin: @escaping @MainActor () -> DeliveryOrigin? = { nil },
        terminalDeadline: @escaping @MainActor (DictationConfig, Double) -> Duration? = { _, _ in .seconds(5) },
        longTakeSleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws {
        let clock = ManualClock()
        self.clock = clock
        microphone = ScriptedMicrophone(clock: { clock.nanoseconds })
        settings.useStubTranscriptionProvider()
        if simulatesBluetooth { settings.set(false, for: SettingsKeys.soundsEnabled) }
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        settings.set(true, for: SettingsKeys.pasteIntoOriginApp)
        let stt = ListeningSTT(streaming: streaming, answers: answers, heard: heard)
        let assembly = try microphone.assembly(runtime, makeSTT: { _ in stt })
        appState = AppState(
            makeDictationSession: { [unowned self] config in
                sessionsStarted += 1
                let session = try await DictationSessionFactory.make(config, assembly: assembly)
                return ObservedDictationSession(session) { [unowned self] event in
                    if case .audioLevel(_, _, .capture) = event { metered.withLock { $0 += 1 } }
                }
            },
            writeTakeAudio: { [saved] samples, url in
                saved.append(samples)
                try await TakeAudioFile.write(samples, to: url)
            },
            playSystemSound: { _ in },
            captureCueRouteForInput: { [microphone] uid in
                if simulatesBluetooth, uid == microphone.uid { return .bluetooth }
                return CaptureCueRoute(inputUID: uid)
            },
            captureDeliveryOrigin: origin, terminalDeadline: terminalDeadline,
            longTakeSleep: longTakeSleep, dictationRouter: router, store: isolated.store)
        await store.whenLoaded()
    }

    func startTake() async throws -> TimedTake {
        appState.startRecording()
        return try await startedTake()
    }

    func startedTake() async throws -> TimedTake {
        #expect(
            await waitForObserved(within: .seconds(2)) {
                self.appState.activeTake != nil && self.appState.microphoneState == .ready
            })
        speak(beforePause, milliseconds: 100)
        #expect(await waitForObserved(within: .seconds(2)) { self.appState.presentationState == .recording })
        return try #require(appState.activeTake)
    }

    func speak(_ value: Float, milliseconds: Int) {
        for _ in 0..<milliseconds {
            if pending.isEmpty { pendingStart = clock.nanoseconds }
            pending += Array(repeating: value, count: samplesPerMillisecond)
            clock.advance(by: .milliseconds(1))
            guard pending.count == tapBuffer else { continue }
            microphone.deliver(pending, capturedAt: pendingStart)
            pending = []
        }
    }

    func waitForSession(buffers: Int) async {
        let limit = ContinuousClock.now + .seconds(2)
        while metered.withLock({ $0 }) < buffers, ContinuousClock.now < limit { await Task.yield() }
        #expect(metered.withLock { $0 } == buffers)
    }

    func settle() async {
        #expect(await waitForObserved(within: .seconds(8)) { self.appState.status == .idle })
        await Task.yield()
    }

    func tearDown() {
        settings.restore()
        isolated.removeFiles()
    }
}

private final class ManualClock: Sendable {
    private let elapsed = Mutex<UInt64>(1_000_000_000_000)

    var nanoseconds: UInt64 { elapsed.withLock { $0 } }
    var hostTime: UInt64 { AudioConvertNanosToHostTime(nanoseconds) }

    func advance(by duration: Duration) {
        elapsed.withLock { $0 += UInt64(duration / .nanoseconds(1)) }
    }
}

private final class SampleLog: Sendable {
    private let storage = Mutex<[Float]>([])

    var samples: [Float] { storage.withLock { $0 } }

    func append(_ samples: [Float]) { storage.withLock { $0 += samples } }
}

private struct ListeningSTT: STTEngine {
    let id = ModuleID(rawValue: "listening-stt")
    let capabilities: STTCapabilities
    let answers: Bool
    let heard: SampleLog

    init(streaming: Bool, answers: Bool, heard: SampleLog) {
        capabilities = STTCapabilities(streaming: streaming, wantsSampleRate: 16_000)
        self.answers = answers
        self.heard = heard
    }

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                switch audio {
                case .samples(let samples, _): heard.append(samples)
                case .stream(let chunks, _):
                    for await chunk in chunks { heard.append(chunk) }
                }
                if !answers { try? await Task.sleep(for: .seconds(60)) }
                continuation.yield(STTResult(text: "hello", state: .final))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
@Observable
private final class ParkedSleeps {
    private(set) var requested: [Duration] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        await withCheckedContinuation { waiters.append($0) }
    }

    func releaseAll() {
        let parked = waiters
        waiters = []
        for waiter in parked { waiter.resume() }
    }
}
