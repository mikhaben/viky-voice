import AppKit
import Foundation
import MCP
import SwiftUI
import Synchronization
import Testing
import VikyEngineAppleTTS
import VikyEngineCore

@testable import VikyVoice

private final class RecorderRaceSession: DictationSessionProtocol, @unchecked Sendable {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation

    init() {
        (events, continuation) = AsyncStream<EngineEvent>.makeStream()
    }

    func boundInputDeviceUID() async -> String? { nil }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn:
            continuation.yield(
                .turnCompleted(turn: 1, transcript: STTResult(text: "", state: .final), timing: TurnTiming()))
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default:
            break
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? {
        Array(repeating: 0.25, count: 32_000)
    }

    func shutdown() async {
        continuation.finish()
    }
}

@MainActor
@Suite("Voice settings and recorder races", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct VoiceSettingsRaceTests {
    private func pumpRunLoop(_ milliseconds: Int = 50) {
        RunLoop.main.run(until: Date().addingTimeInterval(Double(milliseconds) / 1000))
    }

    @Test("mounted VoiceSettingsView preserves valid model and voice written by MCP set_voice")
    func mountedVoiceViewPreservesMCPSetVoiceSelection() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let appState = AppState(store: isolated.store)
        await isolated.store.whenLoaded()

        let suite = "voice-mcp-preserve-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(TTSProviderKind.system.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("", forKey: SettingsKeys.ttsModel)
        defaults.set("", forKey: SettingsKeys.ttsVoice)

        let backend = InMemoryKeychain()
        let visibility = PageVisibility(isShown: true)
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = {
            [STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha (en-US)")]
        }
        hooks.voiceGoogleVoiceLoader = { _ in [] }

        let view = VoiceSettingsView(
            appState: appState,
            defaults: defaults,
            keychainBackend: backend,
            hooks: hooks
        )
        .environment(\.pageVisibility, visibility)
        .themed(.folio, colorScheme: .light)
        .defaultAppStorage(defaults)

        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 720, height: 640),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer {
            window.contentView = nil
            window.close()
        }

        pumpRunLoop(120)

        let registry = MCPToolRegistry.live(
            appState: appState, requestApproval: { _ in .approved }, defaults: defaults)
        let res = try await registry.call(
            name: "set_voice",
            args: [
                "provider": "google",
                "model": "gemini-3.8-flash-lite-tts",
                "voice": "Aoede",
            ])
        #expect(res.isError != true)

        pumpRunLoop(150)

        #expect(defaults.string(forKey: SettingsKeys.ttsProvider) == TTSProviderKind.google.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.ttsModel) == "gemini-3.8-flash-lite-tts")
        #expect(defaults.string(forKey: SettingsKeys.ttsVoice) == "Aoede")
    }

    @Test("hiding VoiceSettingsView stops its own preview while leaving unrelated MCP speech playing")
    func hidingVoiceViewStopsOnlyOwnPreviewNotMCPSpeech() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let mcpEngine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let speech = SpeechCoordinator(
            makeEngine: { _, _ in mcpEngine },
            audioOutput: TestAudioOutput())
        let appState = AppState(store: isolated.store, speech: speech)
        await isolated.store.whenLoaded()

        let suite = "voice-preview-hide-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(TTSProviderKind.system.rawValue, forKey: SettingsKeys.ttsProvider)

        let backend = InMemoryKeychain()
        let visibility = PageVisibility(isShown: true)
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = {
            [STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha (en-US)")]
        }

        let view = VoiceSettingsView(
            appState: appState,
            defaults: defaults,
            keychainBackend: backend,
            hooks: hooks
        )
        .environment(\.pageVisibility, visibility)
        .themed(.folio, colorScheme: .light)
        .defaultAppStorage(defaults)

        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 720, height: 640),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer {
            window.contentView = nil
            window.close()
        }

        pumpRunLoop(100)

        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        _ = try await speech.speak(
            selection: selection, instructions: "", text: "Agent reply", sourceLabel: "Claude", mode: .enqueue)
        #expect(
            await waitForObserved(within: .seconds(5)) {
                speech.isSpeaking && speech.sourceLabel == "Claude"
            })

        visibility.setShown(false)
        pumpRunLoop(80)
        #expect(speech.isSpeaking == true)
        #expect(speech.sourceLabel == "Claude")

        await speech.stopAndWait()
    }

    @Test("hiding VoiceSettingsView stops its own active preview")
    func hidingVoiceViewStopsOwnPreview() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let previewEngine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let speech = SpeechCoordinator(
            makeEngine: { _, _ in previewEngine },
            audioOutput: TestAudioOutput())
        let appState = AppState(store: isolated.store, speech: speech)
        await isolated.store.whenLoaded()

        let suite = "voice-preview-own-stop-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(TTSProviderKind.system.rawValue, forKey: SettingsKeys.ttsProvider)

        let backend = InMemoryKeychain()
        let visibility = PageVisibility(isShown: true)
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = {
            [STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha (en-US)")]
        }

        let view = VoiceSettingsView(
            appState: appState,
            defaults: defaults,
            keychainBackend: backend,
            hooks: hooks
        )
        .environment(\.pageVisibility, visibility)
        .themed(.folio, colorScheme: .light)
        .defaultAppStorage(defaults)

        try await ControlProbePolicy.$isEnabledOverride.withValue(true) {
            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 720, height: 640),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: view)
            window.contentView = hosting
            window.orderFrontImperceptibly()
            defer {
                window.contentView = nil
                window.close()
            }

            pumpRunLoop(120)

            let probe = try #require(
                AccessibilityTestSupport.find(in: hosting, label: "Play voice sample", role: .button))
            #expect(AccessibilityTestSupport.press(probe, in: window) == true)

            #expect(
                await waitForObserved(within: .seconds(5)) {
                    speech.isSpeaking && speech.sourceLabel == VoiceSettingsView.previewSourceLabel
                })

            visibility.setShown(false)
            pumpRunLoop(80)
            #expect(await waitForObserved(within: .seconds(5)) { !speech.isSpeaking })
            await speech.stopAndWait()
        }
    }

    @Test(
        "hiding VoiceSettingsView cancels only its preview and lets a queued MCP reply play",
        arguments: SpeechTestRuntime.allCases)
    func hidingVoiceViewCancelsOnlyOwnPreviewAndPlaysQueuedMCPReply(runtime: SpeechTestRuntime) async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let speech = runtime.coordinator(speakingWith: engine, through: TestAudioOutput())
        let appState = AppState(store: isolated.store, speech: speech)
        await isolated.store.whenLoaded()

        let suite = "voice-preview-queued-mcp-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(TTSProviderKind.system.rawValue, forKey: SettingsKeys.ttsProvider)

        let backend = InMemoryKeychain()
        let visibility = PageVisibility(isShown: true)
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = {
            [STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha (en-US)")]
        }

        let view = VoiceSettingsView(
            appState: appState,
            defaults: defaults,
            keychainBackend: backend,
            hooks: hooks
        )
        .environment(\.pageVisibility, visibility)
        .themed(.folio, colorScheme: .light)
        .defaultAppStorage(defaults)

        try await ControlProbePolicy.$isEnabledOverride.withValue(true) {
            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 720, height: 640),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: view)
            window.contentView = hosting
            window.orderFrontImperceptibly()
            defer {
                window.contentView = nil
                window.close()
            }

            pumpRunLoop(120)

            let probe = try #require(
                AccessibilityTestSupport.find(in: hosting, label: "Play voice sample", role: .button))
            #expect(AccessibilityTestSupport.press(probe, in: window) == true)

            #expect(
                await waitForObserved(within: .seconds(5)) {
                    speech.isSpeaking && speech.sourceLabel == VoiceSettingsView.previewSourceLabel
                })

            let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
            let queued = try await speech.speak(
                selection: selection, instructions: "", text: "Queued MCP reply",
                sourceLabel: "Claude", mode: .enqueue)
            guard case .queued(let position) = queued else {
                Issue.record("expected MCP reply to queue behind preview, got \(queued)")
                await speech.stopAndWait()
                return
            }
            #expect(position == 1)

            visibility.setShown(false)
            pumpRunLoop(80)

            #expect(
                await waitForObserved(within: .seconds(5)) {
                    speech.isSpeaking && speech.sourceLabel == "Claude"
                })
            pumpRunLoop(120)
            #expect(speech.isSpeaking == true)
            #expect(speech.sourceLabel == "Claude")
            #expect(engine.synthesizedTexts.contains("Queued MCP reply"))
            await speech.stopAndWait()
        }
    }

    private enum PreparationInterruption: CaseIterable {
        case cancelRequest, stopEverything, newerInterrupt
    }

    @Test(
        "speech interrupted while its voice is still loading never plays",
        arguments: SpeechTestRuntime.allCases, PreparationInterruption.allCases)
    private func speechInterruptedDuringPreparationNeverPlays(
        runtime: SpeechTestRuntime, interruption: PreparationInterruption
    ) async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let speech = runtime.coordinator(speakingWith: engine)
        let system = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        let cloned = ResolvedTTSSelection(provider: .local, model: LocalTTSBackend.pocketTts.id, voice: "alba")
        _ = try await speech.speak(
            selection: system, instructions: "", text: "Agent reply", sourceLabel: "Agent", mode: .interrupt)

        let loading = AsyncStream.makeStream(of: Void.self)
        speech.findClonedVoice = { _ in
            for await _ in loading.stream {}
            return nil
        }
        let previewID = TTSRequestID(rawValue: "preview")
        let preview = Task {
            try await speech.speak(
                selection: cloned, instructions: "", text: "Preview", sourceLabel: "Preview",
                requestID: previewID, mode: .interrupt)
        }
        let interrupted = Task {
            switch interruption {
            case .cancelRequest:
                preview.cancel()
                speech.cancel(request: previewID)
            case .stopEverything:
                speech.stop()
            case .newerInterrupt:
                _ = try await speech.speak(
                    selection: system, instructions: "", text: "Newer reply", sourceLabel: "Newer", mode: .interrupt)
            }
        }
        try await interrupted.value
        loading.continuation.finish()

        await #expect(throws: SpeechPlaybackError.superseded) { _ = try await preview.value }
        switch interruption {
        case .cancelRequest:
            #expect(!engine.synthesizedTexts.contains("Preview"))
            #expect(speech.isSpeaking)
            #expect(speech.sourceLabel == "Agent")
        case .stopEverything:
            #expect(!engine.synthesizedTexts.contains("Preview"))
            #expect(await waitForObserved(within: .seconds(5)) { !speech.isSpeaking })
        case .newerInterrupt:
            #expect(await waitForObserved(within: .seconds(5)) { speech.sourceLabel == "Newer" })
        }
        await speech.stopAndWait()
    }

    @Test("late ElevenLabs voice response after provider switch does not overwrite the new provider's voice")
    func lateElevenLabsVoiceResponseIgnoredAfterProviderSwitch() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let appState = AppState(store: isolated.store)
        await isolated.store.whenLoaded()

        let suite = "voice-late-elevenlabs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(TTSProviderKind.elevenLabs.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("eleven_v4_turbo", forKey: SettingsKeys.ttsModel)
        defaults.set("", forKey: SettingsKeys.ttsVoice)

        let backend = InMemoryKeychain()
        Keychain.$backend.withValue(backend) {
            _ = Keychain.set("fixture-elevenlabs-value", account: KeychainAccounts.elevenLabs)
        }
        let visibility = PageVisibility(isShown: true)
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = { [] }

        let startedLatch = SettlementLatch()
        let releaseLatch = SettlementLatch()
        defer { releaseLatch.settle() }

        let view = VoiceSettingsView(
            appState: appState,
            defaults: defaults,
            keychainBackend: backend,
            hooks: hooks,
            elevenLabsVoiceLoader: { _ in
                await startedLatch.settle()
                await releaseLatch.wait()
                return [TTSVoiceOption(id: "eleven-late-voice", displayName: "Late Voice")]
            }
        )
        .environment(\.pageVisibility, visibility)
        .themed(.folio, colorScheme: .light)
        .defaultAppStorage(defaults)

        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 720, height: 640),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer {
            window.contentView = nil
            window.close()
        }

        await startedLatch.wait()

        defaults.set(TTSProviderKind.openai.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gpt-realtime-2.1-mini", forKey: SettingsKeys.ttsModel)
        defaults.set("marin", forKey: SettingsKeys.ttsVoice)
        pumpRunLoop(80)

        releaseLatch.settle()
        pumpRunLoop(120)

        #expect(defaults.string(forKey: SettingsKeys.ttsProvider) == TTSProviderKind.openai.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.ttsVoice) == "marin")
    }

    @Test("VoiceSampleRecorder keeps ownership through duration read and discards sample if dismissed during stop")
    func voiceSampleRecorderDismissDuringDurationReadDiscardsSample() async throws {
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let appState = AppState(
            makeDictationSession: { _ in RecorderRaceSession() },
            store: isolated.store)
        await isolated.store.whenLoaded()

        let durationStarted = SettlementLatch()
        let durationRelease = SettlementLatch()
        defer { durationRelease.settle() }
        let recordedURLBox = Mutex<URL?>(nil)

        let recorder = VoiceSampleRecorder(
            appState: appState,
            measureDuration: { url in
                recordedURLBox.withLock { $0 = url }
                await durationStarted.settle()
                await durationRelease.wait()
                return 2.5
            })
        recorder.start()
        #expect(await waitForObserved(within: .seconds(5)) { recorder.isRecording })

        let stopTask = Task { await recorder.stop() }
        await durationStarted.wait()

        #expect(recorder.isBusy == true)
        let alternateURL = isolated.directory.appending(path: "chosen.wav")
        recorder.choose(alternateURL)
        #expect(recorder.sample == nil)

        recorder.dismiss()
        durationRelease.settle()
        await stopTask.value

        #expect(recorder.sample == nil)
        #expect(recorder.isBusy == false)
        let recordedURL = try #require(recordedURLBox.withLock { $0 })
        #expect(
            await waitForObserved(within: .seconds(5)) {
                !FileManager.default.fileExists(atPath: recordedURL.path)
            })
    }
}
