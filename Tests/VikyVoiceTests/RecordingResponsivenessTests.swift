import AppKit
import QuartzCore
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(IsolatedSettings())
struct RecordingResponsivenessTests {
    @Test
    func fluidStartsTheOriginalTintAtOnceAndPaintsTheFade() async throws {
        let frame = NSRect(x: 0, y: 0, width: 40, height: 40)
        let panel = ScreenedPanel(size: frame.size)
        let fluid = FluidWidgetView(frame: frame)
        panel.contentView?.addSubview(fluid)
        defer { panel.close() }

        await fluid.preparation?.value
        let isBenchmark = ProcessInfo.processInfo.environment["VIKY_WIDGET_TIMING"] == "1"
        var times: [Double] = []
        for _ in 0..<(isBenchmark ? 12 : 1) {
            fluid.removeFromSuperview()
            fluid.update(WidgetAnimationInput(state: .idle))
            panel.contentView?.addSubview(fluid)
            #expect(await fluid.comesToShow(WidgetAnimationPalette.idle))
            #expect(await fluid.comesTo { fluid.currentTint == WidgetAnimationPalette.idle })
            let restingLean = violetLean(try #require(fluid.shownColor))
            let goal = WidgetAnimationPalette.recording
            let firstTint = fluid.currentTint.mixed(toward: goal, fraction: swiftMainFirstTintFraction)
            let held = fluid.picture
            let start = CACurrentMediaTime()
            fluid.update(WidgetAnimationInput(state: .recording, levelProvider: { -20 }))
            #expect(fluid.currentTint == firstTint)
            #expect(await fluid.comesTo(within: .milliseconds(100)) { fluid.picture !== held })
            times.append((CACurrentMediaTime() - start) * 1_000)
            let first = violetLean(try #require(fluid.shownColor)) - restingLean
            let travel = await fluid.pictures(for: .milliseconds(400)).compactMap(\.color).map {
                violetLean($0) - restingLean
            }
            let whole = try #require(travel.last)
            #expect(fluid.shows(goal))
            #expect(whole > 0)
            #expect(abs(first) < 0.6 * whole, "\(first) of \(whole) arrived in one step")
            #expect(travel.contains { $0 > 0 && $0 < 0.9 * whole })
            #expect(travel.count { $0 < 0.9 * whole } > 2, "violet arrived through \(travel)")
        }
        if isBenchmark { print("widget.fluid.recordingPictureMs=\(times)") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIKY_WIDGET_TIMING"] == "1"))
    func mountColdWidget() {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let state = AppState(store: fixture.store)
        let existingWindows = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let start = CACurrentMediaTime()
        let controller = StatusWidgetController.shared
        controller.configure(appState: state)
        let elapsed = (CACurrentMediaTime() - start) * 1_000
        let panel = NSApplication.shared.windows.first {
            $0 is NSPanel && !existingWindows.contains(ObjectIdentifier($0))
        }
        #expect(panel?.isVisible == true)
        panel?.close()
        print("widget.cold.configureMs=\(elapsed)")
    }

    @Test
    func recordingWaitsForFirstAudioOnEachTake() async throws {
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        settings.set(AppTheme.prism.rawValue, for: SettingsKeys.appTheme)
        settings.set(WidgetStyle.fluid.rawValue, for: SettingsKeys.widgetStyle)
        settings.set(true, for: SettingsKeys.widgetOverFullScreen)
        defer { settings.restore() }
        TestDataRoot.activate()
        let historyGate = SettlementLatch()
        defer { historyGate.settle() }
        let preset = TransformationPreset(
            id: UUID(), name: "Fixture", provider: .groq, model: "fixture", systemPrompt: "Keep it.")
        let store = Store(
            loadSettings: { ([preset], [Snippet(triggers: ["acme"], expansion: "Acme Corporation")]) },
            loadHistory: {
                await historyGate.wait()
                return []
            })
        var input: NullAudioInput?
        let state = AppState(
            makeDictationSession: { config in
                #expect(config.hints.terms.contains("acme"))
                #expect(store.transformations.map(\.id) == [preset.id])
                #expect(historyGate.isSettled == false)
                let nextInput = NullAudioInput()
                let engine = try EngineSession(modules: EngineModules(audio: nextInput, stt: NullSTT()))
                let events = await engine.events()
                input = nextInput
                return EngineDictationSession(session: engine, input: nextInput, events: events)
            },
            playSystemSound: { _ in },
            captureDeliveryOrigin: { nil },
            store: store)

        let windows = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let controller = StatusWidgetController(presentPanel: { $0.orderFrontImperceptibly() })
        controller.configure(appState: state)
        let panel = try #require(
            NSApplication.shared.windows.first {
                $0 is NSPanel && !windows.contains(ObjectIdentifier($0))
            })
        panel.alphaValue = 0.01
        defer { panel.close() }
        let content = try #require(panel.contentView)
        let fluid = try #require(findView(FluidWidgetView.self, in: content))

        for mode in [HotkeyMode.hold, .toggle] {
            let hotkey = HotkeyController(
                modeProvider: { mode }, isRecording: { state.captureState == .recording },
                onStart: { state.startRecording() }, onStop: { state.beginDeliveryForTesting() },
                onReleaseHold: { state.releaseHold(of: $0) },
                onToggleListening: {}, onCancel: {}, onTogglePause: {}, onOpenMainWindow: {},
                registersShortcuts: false)
            hotkey.handleKeyDown()
            #expect(state.presentationState == .starting)
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while state.microphoneState != .ready || !fluid.shows(WidgetAnimationPalette.starting) {
                if ContinuousClock.now >= deadline { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(fluid.shows(WidgetAnimationPalette.starting))
            #expect(WidgetAnimationPalette.starting.nsColor.saturationComponent < 0.2)
            let activeInput = try #require(input)
            #expect(await activeInput.push(Array(repeating: 0.1, count: 160)))
            while !fluid.shows(WidgetAnimationPalette.recording), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(state.presentationState == .recording)
            #expect(fluid.shows(WidgetAnimationPalette.recording))
            #expect(state.currentMicrophoneLevelDB > -40)
            await state.cancelDictation()
            #expect(state.captureState == .idle)
            input = nil
        }
        historyGate.settle()
        await store.whenLoaded()
    }

    @Test
    func amberWaitsForASlowStartAndDoesNotCarryIntoTheNextTake() async throws {
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        settings.set(AppTheme.prism.rawValue, for: SettingsKeys.appTheme)
        settings.set(WidgetStyle.matrix.rawValue, for: SettingsKeys.widgetStyle)
        defer { settings.restore() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let input = NullAudioInput()
        let state = AppState(
            makeDictationSession: { config in
                let engine = try EngineSession(
                    modules: EngineModules(audio: input, stt: NullSTT()), policy: config.policy)
                return EngineDictationSession(session: engine, input: input, events: await engine.events())
            },
            playSystemSound: { _ in },
            captureDeliveryOrigin: { nil },
            store: fixture.store)
        let (waits, waitStarted) = AsyncStream<SettlementLatch>.makeStream()
        var nextWait = waits.makeAsyncIterator()
        let windows = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let controller = StatusWidgetController(
            slowStart: SlowStartTimer(sleep: {
                let latch = SettlementLatch()
                waitStarted.yield(latch)
                await latch.wait()
            }),
            presentPanel: { $0.orderFrontImperceptibly() })
        controller.configure(appState: state)
        let panel = try #require(
            NSApplication.shared.windows.first {
                $0 is NSPanel && !windows.contains(ObjectIdentifier($0))
            })
        panel.alphaValue = 0.01
        defer { panel.close() }
        let content = try #require(panel.contentView)
        let matrix = try #require(findView(MatrixDotView.self, in: content))
        func settle(
            sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
        ) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
            #expect(
                condition(), "pipeline=\(state.presentationState) color=\(String(describing: matrix.shownColor))",
                sourceLocation: sourceLocation)
        }

        state.startRecording()
        let slowTake = try #require(await nextWait.next())
        try await settle { matrix.shows(WidgetAnimationPalette.starting) }
        slowTake.settle()
        try await settle { matrix.shows(WidgetAnimationPalette.startingSlowly) }
        try await settle { state.microphoneState == .ready }
        #expect(state.presentationState == .starting)
        #expect(await input.push(Array(repeating: 0.1, count: 1_600)))
        try await settle { matrix.shows(WidgetAnimationPalette.recording) }
        await state.cancelDictation()
        try await settle { state.presentationState == .idle }

        state.startRecording()
        let quickTake = try #require(await nextWait.next())
        try await settle { matrix.shows(WidgetAnimationPalette.starting) }
        try await settle { state.microphoneState == .ready }
        #expect(await input.push(Array(repeating: 0.1, count: 1_600)))
        try await settle { matrix.shows(WidgetAnimationPalette.recording) }
        quickTake.settle()
        try await Task.sleep(for: .milliseconds(50))
        #expect(matrix.shows(WidgetAnimationPalette.recording))
        await state.cancelDictation()
    }

    @Test
    func meterFollowsEveryCapturedBuffer() async throws {
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        defer { settings.restore() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let input = NullAudioInput()
        let state = AppState(
            makeDictationSession: { config in
                let engine = try EngineSession(
                    modules: EngineModules(audio: input, stt: NullSTT()), policy: config.policy)
                return EngineDictationSession(session: engine, input: input, events: await engine.events())
            },
            playSystemSound: { _ in },
            captureDeliveryOrigin: { nil },
            store: fixture.store)
        state.startRecording()
        let startDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while state.microphoneState != .ready, ContinuousClock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(state.microphoneState == .ready)

        let samplesPerTapBuffer = 4_800 * 16_000 / 48_000
        for (amplitude, expectedDB) in [(Float(0), Float(-140)), (0.1, -20), (0.01, -40), (0.1, -20)] {
            #expect(await input.push(Array(repeating: amplitude, count: samplesPerTapBuffer)))
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while abs(state.currentMicrophoneLevelDB - expectedDB) > 0.5, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            #expect(abs(state.currentMicrophoneLevelDB - expectedDB) <= 0.5)
        }
        await state.cancelDictation()
    }

    @Test
    func meetingWidgetClaimsRecordingOnlyAfterItsInputsStart() async throws {
        let settings = SettingsScratch()
        settings.set("first-mic", for: SettingsKeys.inputDeviceID)
        settings.set(AppTheme.prism.rawValue, for: SettingsKeys.appTheme)
        settings.set(WidgetStyle.matrix.rawValue, for: SettingsKeys.widgetStyle)
        defer { settings.restore() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-widget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = HeldMeetingSession()
        let state = AppState(playSystemSound: { _ in }, captureDeliveryOrigin: { nil }, store: fixture.store)
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: state, store: MeetingStore(rootURL: root), makeSession: { _, _, _ in session })
        state.configureMeetingCoordinator(coordinator)
        let windows = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let controller = StatusWidgetController(presentPanel: { $0.orderFrontImperceptibly() })
        controller.configure(appState: state)
        let panel = try #require(
            NSApplication.shared.windows.first {
                $0 is NSPanel && !windows.contains(ObjectIdentifier($0))
            })
        panel.alphaValue = 0.01
        defer { panel.close() }
        let content = try #require(panel.contentView)
        let matrix = try #require(findView(MatrixDotView.self, in: content))
        func settle(
            _ color: StateColor, sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !matrix.shows(color), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(matrix.shows(color), sourceLocation: sourceLocation)
            content.layoutSubtreeIfNeeded()
        }

        let starting = Task { await coordinator.startWithConsentForTesting(speakerLabels: false) }
        await session.startGate.entered()
        #expect(coordinator.state == .preparing)
        let floating = MeetingLiveView(
            coordinator: coordinator, speakers: coordinator.speakerStore, models: .shared,
            onClose: {}, onWillEditText: {})
        #expect(floating.phase == .connecting)
        #expect(floating.placeholder == "Connecting…")
        try await settle(WidgetAnimationPalette.starting)

        await session.startGate.open()
        await starting.value
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })
        settings.set("next-mic", for: SettingsKeys.inputDeviceID)
        #expect(coordinator.captureMicrophone == .device(uid: "first-mic", modelID: nil))
        let startedAt = try #require(coordinator.startedAt)
        #expect(floating.phase == .recording(startedAt))
        try await settle(WidgetAnimationPalette.recording)

        let stopping = Task { await coordinator.stop() }
        await session.stopGate.entered()
        #expect(coordinator.state == .stopping)
        try await settle(WidgetAnimationPalette.processing)
        await session.stopGate.open()
        await stopping.value
        #expect(coordinator.captureMicrophone == nil)
    }

    enum OverlapSchedule: CaseIterable, Sendable {
        case earlierFinishesWhileNextRecords
        case earlierFailsAfterNextFinishes
    }

    @Test(
        "overlapping takes keep the next caption, order their deliveries and surface the earlier failure",
        .timeLimit(.minutes(1)), arguments: DictationRuntime.allCases, OverlapSchedule.allCases)
    func overlappingTakesKeepCaptionAndDeliverInOrder(
        runtime: DictationRuntime, schedule: OverlapSchedule
    ) async throws {
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        settings.set(WidgetStyle.matrix.rawValue, for: SettingsKeys.widgetStyle)
        settings.set(false, for: SettingsKeys.soundsEnabled)
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        defer { settings.restore() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let center = LiveTranscriptCenter.shared
        center.endTakeNow()
        defer { center.endTakeNow() }

        let earlierHold = SettlementLatch()
        defer { earlierHold.settle() }
        let providerFailure = EngineFailure(
            module: .stt, kind: .recoverable, code: "http-503", message: "Provider unavailable.")
        let earlier =
            schedule == .earlierFailsAfterNextFinishes
            ? ScriptedTranscription(preview: "alpha preview", failure: providerFailure, hold: earlierHold)
            : ScriptedTranscription(preview: "alpha preview", finalText: "alpha text", hold: earlierHold)
        let later = ScriptedTranscription(preview: "bravo preview", finalText: "bravo text")
        let stt = GatedStreamingSTT([earlier, later])
        let microphone = ScriptedMicrophone()
        let assembly = try microphone.assembly(runtime, makeSTT: { _ in stt })
        let log = OverlapHostLog()
        var labels = ["earlier", "later"]
        let router = DictationRouter()
        router.claim(clientLabel: "overlap host", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        defer { router.release(reason: .released) }
        let state = AppState(
            makeDictationSession: { config in
                let inner = try await DictationSessionFactory.make(config, assembly: assembly)
                let label = labels.removeFirst()
                return ObservedDictationSession(
                    inner, onCommand: { log.note("\(label) command") },
                    onEvent: { log.note("\(label) \($0.redactedName)") })
            },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x08]).write(to: url)
            },
            playSystemSound: { _ in },
            captureDeliveryOrigin: { nil },
            dictationRouter: router,
            store: fixture.store)

        let windows = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let controller = StatusWidgetController(presentPanel: { $0.orderFrontImperceptibly() })
        controller.configure(appState: state)
        let panel = try #require(
            NSApplication.shared.windows.first {
                $0 is NSPanel && !windows.contains(ObjectIdentifier($0))
            })
        panel.alphaValue = 0.01
        defer { panel.close() }

        func record(_ label: String, preview: String) async {
            state.startRecording()
            #expect(await pollUntil { state.microphoneState == .ready }, "\(label) never opened its input")
            #expect(microphone.deliver(Array(repeating: 0.25, count: 16_000)))
            #expect(await pollUntil { center.text == preview }, "\(label) preview never showed")
            log.note("\(label) preview visible")
        }
        func stop(_ label: String) async {
            state.beginDeliveryForTesting()
            #expect(await pollUntil { state.captureState == .idle }, "\(label) never left capture")
        }

        await record("earlier", preview: "alpha preview")
        await stop("earlier")
        await record("later", preview: "bravo preview")

        switch schedule {
        case .earlierFinishesWhileNextRecords:
            earlierHold.settle()
            #expect(await pollUntil { router.queued.count == 1 })
            #expect(router.queued.map(\.text) == ["alpha text"])
            log.note("earlier delivered while later records")
            try await Task.sleep(for: .seconds(2.3))
            #expect(center.text == "bravo preview")
            #expect(center.isActive)
            await stop("later")
            #expect(await pollUntil { router.queued.count == 2 })
            #expect(router.queued.map(\.text) == ["alpha text", "bravo text"])
            #expect(center.isActive)
            #expect(await pollUntil(within: .seconds(5)) { center.isActive == false })
            log.note("later cleared after its own linger")
        case .earlierFailsAfterNextFinishes:
            await stop("later")
            try await Task.sleep(for: .milliseconds(400))
            #expect(router.queued.isEmpty, "the later take was delivered before the earlier one settled")
            #expect(fixture.store.recordings.isEmpty)
            #expect(center.text == "bravo preview")
            earlierHold.settle()
            #expect(await pollUntil { router.queued.count == 1 })
            #expect(await pollUntil { fixture.store.recordings.count == 2 })
            #expect(router.queued.map(\.text) == ["bravo text"])
            #expect(fixture.store.recordings.filter { $0.transcript == "bravo text" }.count == 1)
            let failed = fixture.store.recordings.first { $0.transcript.isEmpty }
            #expect(failed?.errorMessage?.hasPrefix("Transcription failed") == true)
            log.note("earlier failure persisted before the later delivery")
        }
        await state.cancelDictation()

        #expect(log.lines.contains("later turnCompleted"))
        switch schedule {
        case .earlierFinishesWhileNextRecords: #expect(log.lines.contains("earlier turnCompleted"))
        case .earlierFailsAfterNextFinishes: #expect(log.lines.contains("earlier turnFailed"))
        }
        for line in log.lines { print("overlap.\(schedule) implementation=\(runtime) \(line)") }
    }

    private func violetLean(_ color: StateColor) -> Double { color.blue - color.green }

    private func findView<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        if let match = view as? View { return match }
        return view.subviews.lazy.compactMap { findView(type, in: $0) }.first
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIKY_HISTORY_TIMING"] == "1"))
    func firstRecordingWithExistingHistory() async throws {
        TestDataRoot.activate()
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        settings.set(0, for: SettingsKeys.maxRecordings)
        defer { settings.restore() }

        let root = Store.appSupportDirectory
        let encoder = JSONEncoder()
        let snippets = [Snippet(triggers: ["acme"], expansion: "Acme Corporation")]
        try encoder.encode(snippets).write(to: root.appending(path: "snippets.json"))
        for count in [100, 2_000] {
            let rows = (0..<count).map { index in
                RecordingEntry(
                    id: UUID(), date: .now, duration: 60,
                    transcript: String(repeating: "A sample sentence for the recording history. ", count: 40),
                    provider: "Fixture", model: "Fixture", fileName: "\(index).m4a")
            }
            try encoder.encode(rows).write(to: root.appending(path: "recordings.json"))
            var firstTakeTimes: [Double] = []
            var settledTakeTimes: [Double] = []
            for _ in 0..<10 {
                let store = Store()
                var elapsed: Double?
                let start = Mutex(CACurrentMediaTime())
                let state = AppState(
                    makeDictationSession: { config in
                        elapsed = (CACurrentMediaTime() - start.withLock { $0 }) * 1_000
                        #expect(config.hints.terms.contains("acme"))
                        let input = NullAudioInput()
                        let engine = try EngineSession(modules: EngineModules(audio: input, stt: NullSTT()))
                        return EngineDictationSession(session: engine, input: input, events: await engine.events())
                    },
                    playSystemSound: { _ in },
                    captureDeliveryOrigin: { nil },
                    store: store)
                for isFirst in [true, false] {
                    elapsed = nil
                    start.withLock { $0 = CACurrentMediaTime() }
                    state.startRecording()
                    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                    while elapsed == nil, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    let time = try #require(elapsed)
                    if isFirst { firstTakeTimes.append(time) } else { settledTakeTimes.append(time) }
                    await state.cancelDictation()
                    await store.whenLoaded()
                }
            }
            print("record.history.rows=\(count) firstMs=\(firstTakeTimes) settledMs=\(settledTakeTimes)")
        }
    }
}

private actor HeldGate {
    private var hasEntered = false
    private var isOpen = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var openWaiter: CheckedContinuation<Void, Never>?

    func hold() async {
        hasEntered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        if !isOpen { await withCheckedContinuation { openWaiter = $0 } }
    }

    func entered() async {
        if !hasEntered { await withCheckedContinuation { enteredWaiter = $0 } }
    }

    func open() {
        isOpen = true
        openWaiter?.resume()
        openWaiter = nil
    }
}

private struct HeldMeetingSession: MeetingSessionProtocol {
    let startGate = HeldGate()
    let stopGate = HeldGate()
    private let feed = AsyncStream<MeetingEvent>.makeStream()

    func events() async -> AsyncStream<MeetingEvent> { feed.stream }
    func start(_ request: MeetingStartRequest) async throws {
        await startGate.hold()
        feed.continuation.yield(.stateChanged(.recording))
    }
    func stop() async -> MeetingResult {
        await stopGate.hold()
        return MeetingResult(state: .completed, durationSeconds: 1, segments: [])
    }
    func cancel() async -> MeetingResult { MeetingResult(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        MeetingResult(state: .partial, durationSeconds: 0, segments: [])
    }
}

@MainActor
final class OverlapHostLog {
    private(set) var lines: [String] = []

    func note(_ line: String) {
        lines.append(line)
    }
}

extension EngineEvent {
    fileprivate var redactedName: String {
        switch self {
        case .turnStarted: "turnStarted"
        case .sttPartial: "sttPartial"
        case .turnCompleted: "turnCompleted"
        case .turnFailed: "turnFailed"
        case .turnCancelled: "turnCancelled"
        case .sessionState(let state): "sessionState.\(state)"
        default: "other"
        }
    }
}
