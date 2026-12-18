import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Injected dictation sessions", .serialized, IsolatedSettings())
struct TakeSessionInjectionTests {
    @MainActor
    @Test("AppState starts and cancels through the injected session factory")
    func appStateUsesInjectedSession() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer {
            settings.restore()
        }
        settings.useStubTranscriptionProvider()

        let session = ScriptedDictationSession()
        var received: DictationConfig?
        let appState = AppState(
            makeDictationSession: { config in
                received = config
                return session
            }, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        for _ in 0..<12 { await Task.yield() }
        await appState.cancelDictation()

        #expect(received?.provider == .custom)
        #expect(received?.customModelID == "test-model")
        #expect(received?.policy.silenceFloorDBFS == -45)
        #expect(received?.policy.minTakeSeconds == 0.3)
        #expect(received?.policy.retainTakeAudio == true)
        #expect(received?.policy.sttTimeoutSeconds == 330)
        #expect(received?.policy.stallReportSeconds == 10)
        #expect(
            session.commands.contains { command in
                if case .startTurn = command { return true }
                return false
            })
        #expect(
            session.commands.contains { command in
                if case .cancelTurn = command { return true }
                return false
            })
    }

    @MainActor
    @Test("an unsolicited engine failure still surfaces and persists through a take job")
    func unsolicitedFailureUsesTheNormalTakePath() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer {
            settings.restore()
        }
        settings.useStubTranscriptionProvider()

        let session = TerminalDictationSession()
        let appState = AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x01]).write(to: url)
            }, store: fixture.store)
        await appState.store.whenLoaded()
        let before = appState.store.recordings.count
        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        session.emitFailure(
            EngineFailure(
                module: .audioInput, kind: .recoverable, code: "no-input-device",
                message: "No microphone input device is available."))
        for _ in 0..<100 {
            await Task.yield()
            if appState.store.recordings.count > before { break }
        }

        #expect(appState.captureState == .idle)
        #expect(
            appState.microphoneState
                == .unavailable(
                    "No microphone input device is available."))
        #expect(appState.store.recordings.count == before + 1)
        let entry = appState.store.recordings[0]
        #expect(entry.errorMessage?.contains("Recording failed") == true)
        #expect(entry.errorMessage?.contains("Transcription failed") == false)
        #expect(FileManager.default.fileExists(atPath: entry.fileURL.path))
    }

    @MainActor
    @Test("an input that fails after captured audio is a recording failure and an STT failure is not")
    func failureAfterSamplesIsClassifiedByModule() async {
        for (failure, label) in [
            (
                EngineFailure(module: .audioInput, kind: .recoverable, code: "device-gone", message: "Device gone."),
                "Recording failed"
            ),
            (
                EngineFailure(module: .stt, kind: .recoverable, code: "http-500", message: "Server error."),
                "Transcription failed"
            ),
        ] {
            let fixture = IsolatedStore()
            defer { fixture.removeFiles() }
            let settings = SettingsScratch()
            defer { settings.restore() }
            settings.useStubTranscriptionProvider()

            let session = TerminalDictationSession()
            let appState = AppState(
                makeDictationSession: { _ in session },
                writeTakeAudio: { _, url in
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data([0x02]).write(to: url)
                }, store: fixture.store)
            await appState.store.whenLoaded()
            appState.startRecording()
            for _ in 0..<20 { await Task.yield() }
            session.emitLevel()
            for _ in 0..<20 where appState.currentMicrophoneLevelDB < -100 { await Task.yield() }
            session.emitFailure(failure)
            for _ in 0..<100 where appState.store.recordings.isEmpty { await Task.yield() }

            #expect(appState.store.recordings.first?.errorMessage?.hasPrefix(label) == true, "\(failure.module)")
        }
    }

    @MainActor
    @Test("a real session over a microphone that refuses to open is a recording failure")
    func refusedMicrophoneIsARecordingFailure() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()

        let input = RefusingAudioInput(
            failure: EngineFailure(
                module: .audioInput, kind: .recoverable, code: "mic-denied", message: "denied"))
        let assembly = scriptedAssembly(input: input)
        let appState = AppState(
            makeDictationSession: { try await DictationSessionFactory.make($0, assembly: assembly) },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x03]).write(to: url)
            },
            playSystemSound: { _ in }, store: fixture.store)
        await appState.store.whenLoaded()
        appState.startRecording()
        #expect(await waitForObserved(within: .seconds(5)) { appState.store.recordings.isEmpty == false })

        let entry = try #require(appState.store.recordings.first)
        #expect(entry.errorMessage?.hasPrefix("Recording failed") == true)
        #expect(appState.microphoneState == .unavailable(EngineFailureMessages.micDeniedMessage))
    }

    @MainActor
    @Test("a real session whose STT throws after capture is a transcription failure")
    func throwingSTTIsATranscriptionFailure() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()

        let input = NullAudioInput()
        let stt = GatedStreamingSTT([
            ScriptedTranscription(
                failure: EngineFailure(module: .stt, kind: .recoverable, code: "http-500", message: "Server error."))
        ])
        let assembly = scriptedAssembly(input: input, makeSTT: { _ in stt })
        let appState = AppState(
            makeDictationSession: { try await DictationSessionFactory.make($0, assembly: assembly) },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x04]).write(to: url)
            },
            playSystemSound: { _ in }, store: fixture.store)
        await appState.store.whenLoaded()
        appState.startRecording()
        #expect(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })
        #expect(await input.push(Array(repeating: 0.25, count: 16_000)))
        #expect(await pollUntil { appState.currentMicrophoneLevelDB > -100 })
        appState.beginDeliveryForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { appState.store.recordings.isEmpty == false })

        let entry = try #require(appState.store.recordings.first)
        #expect(entry.errorMessage?.hasPrefix("Transcription failed") == true)
    }

    @MainActor
    @Test("a late input failure from an earlier take cannot overwrite the next take's microphone state")
    func lateInputFailureLeavesTheNextTakeReady() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()

        let first = TerminalDictationSession()
        let second = TerminalDictationSession()
        var sessions: [any DictationSessionProtocol] = [first, second]
        let appState = AppState(
            makeDictationSession: { _ in sessions.removeFirst() },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x05]).write(to: url)
            },
            playSystemSound: { _ in }, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        #expect(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })
        appState.beginDeliveryForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { appState.captureState == .idle })

        appState.startRecording()
        #expect(await waitForObserved(within: .seconds(5)) { appState.captureState == .recording })
        #expect(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })

        first.emitFailure(
            EngineFailure(module: .audioInput, kind: .recoverable, code: "device-gone", message: "Device gone."))
        #expect(await waitForObserved(within: .seconds(5)) { appState.store.recordings.isEmpty == false })

        #expect(appState.captureState == .recording)
        #expect(appState.microphoneState == .ready)
        await appState.cancelDictation()
    }

    @MainActor
    @Test("a late take from another session cannot clear or rewrite the current caption")
    func lateTakeLeavesTheCurrentCaption() async throws {
        let center = LiveTranscriptCenter.shared
        center.endTakeNow()
        defer { center.endTakeNow() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)

        let first = TerminalDictationSession()
        let second = TerminalDictationSession()
        var sessions: [any DictationSessionProtocol] = [first, second]
        let appState = AppState(
            makeDictationSession: { _ in sessions.removeFirst() },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x07]).write(to: url)
            },
            playSystemSound: { _ in }, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        #expect(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })
        appState.beginDeliveryForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { appState.captureState == .idle })

        appState.startRecording()
        #expect(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })
        second.emitPartial("second take words")
        #expect(await waitForObserved(within: .seconds(5)) { center.text == "second take words" })

        first.emitPartial("stale first words")
        first.emitCompleted("first take")
        #expect(await waitForObserved(within: .seconds(5)) { appState.store.recordings.isEmpty == false })
        second.emitPartial("second take words continue")
        #expect(await waitForObserved(within: .seconds(5)) { center.text == "second take words continue" })

        #expect(center.isActive)
        await appState.cancelDictation()
    }

    @MainActor
    @Test("a failed voice sample cannot report a successful start")
    func failedVoiceSampleDoesNotReportSuccess() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let session = FailingVoiceSampleSession()
        let appState = AppState(makeDictationSession: { _ in session }, store: fixture.store)
        #expect(await appState.startVoiceSample() == false)
        #expect(appState.captureState == .idle)
        if case .unavailable = appState.microphoneState {
        } else {
            Issue.record("failed voice sample left microphone state ready")
        }
    }

    @MainActor
    @Test("a normal take plays the configured stop sound after the gates")
    func normalTakePlaysStopSound() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer {
            settings.restore()
        }
        settings.useStubTranscriptionProvider()
        settings.set(true, for: SettingsKeys.soundsEnabled)
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        settings.set("start-test", for: SettingsKeys.startSoundName)
        settings.set("stop-test", for: SettingsKeys.stopSoundName)
        settings.set("complete-test", for: SettingsKeys.completeSoundName)

        let session = TerminalDictationSession()
        let sounds = SoundProbe()
        let appState = AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x04]).write(to: url)
            },
            playSystemSound: { sounds.append($0) }, store: fixture.store)
        await appState.store.whenLoaded()
        let before = appState.store.recordings.count
        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        #expect(sounds.values().isEmpty)

        // The stop tone marks the end of recording, so it must have fired BEFORE the transcript
        // arrives — it used to wait for `.completed`, i.e. a cloud round-trip later.
        appState.beginDeliveryForTesting()
        for _ in 0..<20 { await Task.yield() }
        #expect(sounds.values() == ["stop-test"])

        session.emitCompleted("hello")
        for _ in 0..<100 {
            await Task.yield()
            if appState.store.recordings.count > before { break }
        }

        for _ in 0..<100 {
            await Task.yield()
            if sounds.values().last == "complete-test" { break }
        }
        let playedSounds = sounds.values()
        #expect(playedSounds == ["stop-test", "complete-test"])
    }

    @MainActor
    @Test("cancelling during transformation cancels the job and skips delivery")
    func cancelDuringTransformationCancelsTheTask() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer {
            settings.restore()
        }
        settings.useStubTranscriptionProvider()

        let session = TerminalDictationSession()
        let transform = HangingTransformation()
        let preset = TransformationPreset(
            id: UUID(), name: "test", provider: .groq, model: "test", systemPrompt: "test")
        let appState = AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x03]).write(to: url)
            },
            runTransformation: { _, _, _, _ in try await transform.run() }, store: fixture.store)
        await appState.store.whenLoaded()
        appState.store.addTransformation(preset)
        settings.capture("activeTransformationID")
        appState.store.activeTransformationID = preset.id
        let before = appState.store.recordings.count
        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        session.emitCompleted("hello")
        await transform.waitUntilStarted()
        await appState.cancelActiveTake()
        for _ in 0..<100 {
            await Task.yield()
            if appState.store.recordings.count > before { break }
        }

        #expect(await transform.wasCancelled())
        #expect(appState.store.recordings.count == before + 1)
        let entry = appState.store.recordings[0]
        #expect(entry.errorMessage == "Cancelled during transformation")
    }

    @MainActor
    @Test("a take transforms with the preset captured at hand-off, not a mid-take settings change")
    func transformUsesHandoffPreset() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer {
            settings.restore()
        }
        settings.useStubTranscriptionProvider()

        let session = TerminalDictationSession()
        let transform = HangingTransformation()
        let presetA = TransformationPreset(
            id: UUID(), name: "A", provider: .groq, model: "model-A", systemPrompt: "A")
        let presetB = TransformationPreset(
            id: UUID(), name: "B", provider: .openai, model: "model-B", systemPrompt: "B")
        let captured = Mutex<(TransformProviderKind, String)?>(nil)
        let appState = AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x03]).write(to: url)
            },
            runTransformation: { provider, model, _, _ in
                captured.withLock { $0 = (provider, model) }
                return try await transform.run()
            }, store: fixture.store)
        await appState.store.whenLoaded()
        appState.store.addTransformation(presetA)
        appState.store.addTransformation(presetB)
        settings.capture("activeTransformationID")
        appState.store.activeTransformationID = presetA.id

        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        // Hand off now — this snapshots the active preset (A) into the job.
        appState.beginDeliveryForTesting()
        // Mid-take settings change: the active preset is now B.
        appState.store.activeTransformationID = presetB.id
        // Deliver the transcript; the transform must use the snapped A, not the now-active B.
        session.emitCompleted("hello")
        await transform.waitUntilStarted()
        let snap = captured.withLock { $0 }
        #expect(snap?.0 == .groq)
        #expect(snap?.1 == "model-A")
        await appState.cancelActiveTake()
        for _ in 0..<100 { await Task.yield() }
    }

    @MainActor
    @Test("a save-location change rehomes audio before history persistence", .timeLimit(.minutes(1)))
    func saveLocationChangeRehomesCompletedAudio() async {
        let fixture = IsolatedStore()
        let settings = SettingsScratch()
        let oldDirectory = FileManager.default.temporaryDirectory.appending(path: "viky-old-\(UUID())")

        let session = TerminalDictationSession()
        let appState = AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x02]).write(to: url)
            }, store: fixture.store)
        await appState.store.whenLoaded()
        let before = appState.store.recordings.count
        settings.useStubTranscriptionProvider()
        settings.set(oldDirectory.path, for: SettingsKeys.recordingsPath)
        appState.startRecording()
        settings.restore()
        let changedDirectory = Store.recordingsDirectory
        for _ in 0..<20 { await Task.yield() }
        session.emitFailure(
            EngineFailure(
                module: .stt, kind: .recoverable, code: "test-stt-failed", message: "test failure"))
        let settled = await waitForObserved(within: .seconds(10)) {
            appState.store.recordings.count > before && appState.status == .idle
        }
        guard settled else {
            Issue.record(
                "the take never settled: \(appState.settledTakeDiagnostics); fixture kept at \(fixture.directory.path)")
            return
        }

        #expect(appState.store.recordings.count == before + 1)
        let entry = appState.store.recordings[0]
        #expect(changedDirectory.path != oldDirectory.path)
        #expect(entry.fileURL.deletingLastPathComponent().path == changedDirectory.path)
        #expect(FileManager.default.fileExists(atPath: entry.fileURL.path))
        #expect(
            FileManager.default.fileExists(
                atPath: oldDirectory.appending(path: entry.fileName).path) == false)
        try? FileManager.default.removeItem(at: entry.fileURL)
        try? FileManager.default.removeItem(at: oldDirectory)
        fixture.removeFiles()
    }

    @MainActor
    @Test("a delayed successful delivery leaves a newer microphone recovery card visible")
    func olderDeliveryPreservesMicrophoneError() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        let center = WidgetCardCenter.shared
        defer { center.clearOnPreflightPass() }
        let first = TerminalDictationSession()
        let second = TerminalDictationSession()
        var sessions = [first, second]
        let appState = AppState(
            makeDictationSession: { _ in sessions.removeFirst() },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x05]).write(to: url)
            },
            playSystemSound: { _ in }, store: fixture.store)
        await appState.store.whenLoaded()
        appState.startRecording()
        try #require(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })
        appState.beginDeliveryForTesting()
        try #require(await waitForObserved(within: .seconds(5)) { appState.captureState == .idle })
        appState.startRecording()
        try #require(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })
        second.emitFailure(
            EngineFailure(
                module: .audioInput, kind: .recoverable, code: "input-device-changed", message: "Device changed"))
        try #require(await waitForObserved(within: .seconds(5)) { center.errorCard != nil })
        let card = try #require(center.errorCard)
        first.emitCompleted("first")
        try #require(await waitForObserved(within: .seconds(5)) { appState.store.recordings.count == 2 })
        #expect(center.errorCard?.id == card.id)
        #expect(center.errorCard?.fix == .settings(.recording, focus: nil))
        center.dismissError(card.id)
        #expect(center.errorCard == nil)
    }

    @MainActor
    @Test("two injected AppState takes settle in capture order")
    func twoTakeTailsStayOrdered() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer {
            settings.restore()
        }
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.soundsEnabled)
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)

        let first = TerminalDictationSession()
        let second = TerminalDictationSession()
        var sessions = [first, second]
        let appState = AppState(
            makeDictationSession: { _ in sessions.removeFirst() },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x05]).write(to: url)
            }, store: fixture.store)
        await appState.store.whenLoaded()
        let before = appState.store.recordings.count

        func startTake() async throws {
            appState.startRecording()
            try #require(
                await waitForObserved(within: .seconds(10)) {
                    appState.captureState == .recording && appState.microphoneState == .ready
                })
        }

        try await startTake()
        appState.beginDeliveryForTesting()
        try #require(await waitForObserved(within: .seconds(10)) { appState.captureState == .idle })
        try await startTake()
        second.emitCompleted("second")
        first.emitCompleted("first")
        let settled = await waitForObserved(within: .seconds(10)) {
            appState.store.recordings.count >= before + 2 && appState.status == .idle
        }
        try #require(settled, "the takes never settled: \(appState.settledTakeDiagnostics)")
        #expect(appState.store.recordings.count == before + 2)
        #expect(Array(appState.store.recordings.prefix(2).map(\.transcript)) == ["second", "first"])
    }

    @MainActor
    @Test("a voice sample waiting for discard gives capture to the pending meeting lease", .timeLimit(.minutes(1)))
    func voiceSampleCannotClaimAfterMeetingLease() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        defer { settings.restore() }

        let discard = AsyncStream<Void>.makeStream()
        let dictation = ScriptedDictationSession {
            for await _ in discard.stream {}
        }
        let sample = ScriptedDictationSession()
        var sessions = [dictation, sample]
        let appState = AppState(
            makeDictationSession: { _ in sessions.removeFirst() }, playSystemSound: { _ in },
            captureDeliveryOrigin: { nil }, store: fixture.store)
        try #require(appState.startRecording() != nil)
        try #require(await waitForObserved(within: .seconds(5)) { appState.microphoneState == .ready })

        let sampling = Task { await appState.startVoiceSample() }
        #expect(await waitForObserved(within: .seconds(5)) { appState.captureState == .idle })
        let acquiring = Task { try await appState.acquireMeetingCaptureLease() }
        #expect(await waitForObserved(within: .seconds(5)) { appState.isMeetingCaptureLeased })

        discard.continuation.finish()
        let sampleStarted = await sampling.value
        let lease = try? await acquiring.value
        #expect(sampleStarted == false)
        #expect(appState.captureState == .idle)
        #expect(sessions.count == 1)
        #expect(lease != nil)
        if sampleStarted { await appState.cancelDictation() }
        await lease?.release()
    }

    /// Starting a voice-clone sample used to run the cancel hotkey's action, which reached past the
    /// idle capture and cancelled the newest transcribing dictation. Capture is the only thing the
    /// sample needs.
    @MainActor
    @Test("starting a voice sample leaves a transcribing dictation to complete", .timeLimit(.minutes(1)))
    func voiceSampleLeavesTranscribingJobAlone() async {
        let fixture = IsolatedStore()
        let router = DictationRouter()
        router.claim(clientLabel: "voice sample test", leaseSeconds: DictationRouter.leaseDefaultSeconds)

        let dictation = TerminalDictationSession()
        let sample = ScriptedDictationSession()
        var sessions: [any DictationSessionProtocol] = [dictation, sample]
        let appState = AppState(
            makeDictationSession: { _ in sessions.removeFirst() },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x06]).write(to: url)
            },
            playSystemSound: { _ in }, dictationRouter: router, store: fixture.store)
        await appState.store.whenLoaded()
        let before = appState.store.recordings.count

        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        appState.startRecording()
        settings.restore()
        for _ in 0..<20 { await Task.yield() }
        appState.beginDeliveryForTesting()
        for _ in 0..<20 { await Task.yield() }
        #expect(appState.captureState == .idle)
        #expect(appState.status == .transcribing)

        #expect(await appState.startVoiceSample())
        dictation.emitCompleted("still delivered")
        let settled = await waitForObserved(within: .seconds(10)) {
            appState.store.recordings.count > before && appState.queuedProcessingCount == 0
        }
        guard settled else {
            Issue.record(
                "the take never settled: \(appState.settledTakeDiagnostics); fixture kept at \(fixture.directory.path)")
            return
        }

        #expect(appState.store.recordings.count == before + 1)
        let entry = appState.store.recordings.first
        #expect(entry?.transcript == "still delivered")
        #expect(entry?.errorMessage == nil)
        #expect(router.queued.map(\.text) == ["still delivered"])
        await appState.cancelDictation()
        fixture.removeFiles()
    }
}

@MainActor
final class ScriptedDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    let resolvedInputDeviceUID: String? = nil
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let beforeCancel: @MainActor () async -> Void
    private(set) var commands: [EngineCommand] = []

    init(beforeCancel: @escaping @MainActor () async -> Void = {}) {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
        self.beforeCancel = beforeCancel
    }

    func send(_ command: EngineCommand) async {
        commands.append(command)
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .cancelTurn(let reason):
            await beforeCancel()
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        case .stopTurn:
            continuation.yield(.sessionState(.transcribing))
        default:
            break
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }

    func shutdown() async {
        continuation.finish()
    }
}

private final class SoundProbe: @unchecked Sendable {
    private let valuesStorage = Mutex<[String]>([])

    func append(_ value: String) {
        valuesStorage.withLock { $0.append(value) }
    }

    func values() -> [String] {
        valuesStorage.withLock { $0 }
    }
}

private actor HangingTransformation {
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var cancelled = false
    private var runWaiter: CheckedContinuation<String, any Error>?

    func run() async throws -> String {
        started = true
        startWaiter?.resume()
        startWaiter = nil
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                runWaiter = continuation
            }
        } onCancel: {
            Task { await self.cancelRun() }
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func wasCancelled() -> Bool { cancelled }

    private func cancelRun() {
        cancelled = true
        runWaiter?.resume(throwing: CancellationError())
        runWaiter = nil
    }
}

@MainActor
private final class FailingVoiceSampleSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    let resolvedInputDeviceUID: String? = nil
    private let continuation: AsyncStream<EngineEvent>.Continuation

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        if case .startTurn = command {
            continuation.yield(
                .turnFailed(
                    turn: 1,
                    failure: EngineFailure(
                        module: .audioInput, kind: .recoverable, code: "no-input-device",
                        message: "No microphone input device is available."),
                    timing: TurnTiming()))
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }
    func shutdown() async { continuation.finish() }
}

@MainActor
private final class TerminalDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    let resolvedInputDeviceUID: String? = nil
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let samples = [Float](repeating: 0.25, count: 16_000)

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn:
            continuation.yield(.sessionState(.transcribing))
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default:
            break
        }
    }

    func emitFailure(_ failure: EngineFailure) {
        continuation.yield(.turnFailed(turn: 1, failure: failure, timing: TurnTiming()))
    }

    func emitLevel() {
        continuation.yield(.audioLevel(rms: 0.1, peak: 0.2, source: .capture))
    }

    func emitPartial(_ text: String) {
        continuation.yield(.sttPartial(turn: 1, text: text, state: .preview, language: nil))
    }

    func emitCompleted(_ text: String) {
        continuation.yield(
            .turnCompleted(
                turn: 1, transcript: STTResult(text: text, state: .final), timing: TurnTiming()))
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { samples }

    func shutdown() async { continuation.finish() }
}

@Suite("Move-to-Trash default read")
struct DeleteToTrashDefaultTests {
    @Test("an absent deleteToTrash key resolves to the true SettingsDefaults default, not false")
    func absentKeyResolvesToDefault() throws {
        let suite = "delete-to-trash-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(defaults.bool(forKey: SettingsKeys.deleteToTrash) == false)
        #expect(SettingsDefaults.deleteToTrash == true)
        #expect(defaults.setting(SettingsKeys.deleteToTrash, default: SettingsDefaults.deleteToTrash) == true)
    }

    @Test("an explicit false is preserved")
    func explicitFalseIsPreserved() throws {
        let suite = "delete-to-trash-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: SettingsKeys.deleteToTrash)
        #expect(defaults.setting(SettingsKeys.deleteToTrash, default: SettingsDefaults.deleteToTrash) == false)
    }
}
