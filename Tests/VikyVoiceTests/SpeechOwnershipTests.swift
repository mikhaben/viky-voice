import AppKit
import Foundation
import MCP
import Synchronization
import Testing
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@Suite("One speech coordinator across the app", .serialized, .timeLimit(.minutes(1)), IsolatedSettings())
@MainActor
struct SpeechOwnershipTests {
    @Test("a take silences MCP replies and holds later ones until it ends")
    func takeHoldsMCPReplies() async throws {
        let host = try await SpeechHost()
        defer { host.tearDown() }
        let playing = try await host.speak("playing")
        #expect(playing.status == "playing")
        let queued = try await host.speak("queued")
        #expect(queued == SpeechHost.Reply(status: "queued", position: 1))
        await host.engine.waitForSynthesis(count: 1)

        let take = try await host.startTake()
        let held = try await host.speak("held")
        #expect(held == SpeechHost.Reply(status: "queued", position: 1))
        #expect(host.engine.synthesizedTexts == ["playing"])

        #expect(host.appState.cancelTake(take))
        await host.engine.waitForSynthesis(count: 2)
        #expect(host.engine.synthesizedTexts == ["playing", "held"])
        await host.appState.speech.stopAndWait()
    }

    @Test("the cancel hotkey drops an MCP reply held behind the take and lets the next one play")
    func cancelDropsHeldReply() async throws {
        let host = try await SpeechHost()
        defer { host.tearDown() }
        _ = try await host.startTake()
        _ = try await host.speak("held")

        await host.appState.cancelDictation()
        #expect(await pollUntil { host.appState.speech.hasLiveSpeechRequest == false })
        #expect(host.engine.synthesisCount == 0)

        _ = try await host.speak("next")
        await host.engine.waitForSynthesis(count: 1)
        #expect(host.engine.synthesizedTexts == ["next"])
        await host.appState.speech.stopAndWait()
    }

    @Test("stopping the MCP server drops a held reply and leaves speech ready for the next one")
    func serverShutdownDropsHeldReply() async throws {
        let host = try await SpeechHost()
        defer { host.tearDown() }
        host.settings.set(false, for: SettingsKeys.mcpServerEnabled)
        let server = MCPServerController()
        server.configure(appState: host.appState)
        let take = try await host.startTake()
        _ = try await host.speak("held")

        await server.shutdown()
        #expect(host.appState.speech.hasLiveSpeechRequest == false)
        #expect(host.appState.speech.acceptingRequests)

        #expect(host.appState.cancelTake(take))
        _ = try await host.speak("next")
        await host.engine.waitForSynthesis(count: 1)
        #expect(host.engine.synthesizedTexts == ["next"])
        await host.appState.speech.stopAndWait()
    }

    @Test("the widget offers to stop an MCP reply and its menu stops it")
    func widgetStopsMCPReply() async throws {
        _ = NSApplication.shared
        let host = try await SpeechHost(engine: ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true))
        defer { host.tearDown() }
        _ = try await host.speak("reply")
        #expect(await pollUntil { WidgetCommand.primary(in: host.appState) == .stopSpeaking })

        let widget = StatusWidgetController(appState: host.appState)
        let menu = NSMenu()
        widget.menuNeedsUpdate(menu)
        let stop = try #require(
            menu.items.firstIndex { $0.representedObject as? WidgetCommand == .stopSpeaking })
        menu.performActionForItem(at: stop)

        #expect(await pollUntil { host.appState.speech.hasLiveSpeechRequest == false })
        #expect(WidgetCommand.available(in: host.appState).contains(.stopSpeaking) == false)
    }

    @Test("memory pressure keeps the voice model an MCP reply is using")
    func memoryPressureKeepsLeasedVoice() async throws {
        let host = try await SpeechHost()
        defer { host.tearDown() }
        let evictions = EvictionProbe()
        let resident = ModelProvisioners.ResidentModel(route: SpeechHost.voiceRoute) {
            evictions.count.withLock { $0 += 1 }
        }
        _ = try await host.speak("reply")
        await host.engine.waitForSynthesis(count: 1)

        #expect(host.appState.isIdleForMemoryPressure == false)
        await host.appState.modelLifecycle.unload(resident)
        #expect(evictions.count.withLock { $0 } == 0)

        await host.appState.speech.stopAndWait()
        #expect(await pollUntil { host.appState.isIdleForMemoryPressure })
        for _ in 0..<1_000 where evictions.count.withLock({ $0 }) == 0 {
            await host.appState.modelLifecycle.unload(resident)
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(evictions.count.withLock { $0 } == 1)
    }
}

@MainActor
private final class SpeechHost {
    struct Reply: Decodable, Equatable {
        let status: String
        let position: Int?
    }

    static var voiceRoute: ModelProvisioners.Route { ModelProvisioners.tts(for: .supertonic3) }

    let engine: ScriptedTTSEngine
    let settings = SettingsScratch()
    let appState: AppState
    private let registry: MCPToolRegistry
    private let isolated = IsolatedStore()

    init(engine: ScriptedTTSEngine = ScriptedTTSEngine(yieldsFirstChunk: false)) async throws {
        self.engine = engine
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.deleteToTrash)
        let route = SpeechHost.voiceRoute
        try TestDataRoot.requireInside(route.directory)
        let lifecycle = try ModelLifecycleCase.rust.open()
        let dictation = try ScriptedMicrophone().rustRuntime(lifecycle: lifecycle)
        let assembly = VoiceAssembly.rust(
            modelStores: ModelStores(lifecycle: lifecycle),
            makeRuntime: { _ in dictation },
            makeSpeech: { lifecycle in
                SpeechCoordinator(
                    makeAdapter: { _, _ in
                        .engine(LeasedTTSEngine(engine: engine, route: route, lifecycle: lifecycle))
                    },
                    audioOutput: TestAudioOutput())
            })
        let router = DictationRouter()
        appState = assembly.makeAppState(dictationRouter: router, store: isolated.store)
        registry = .live(
            appState: appState, requestApproval: { _ in .denied }, defaults: SettingsPreferences.defaults,
            router: router)
        await isolated.store.whenLoaded()
    }

    func speak(_ text: String) async throws -> Reply {
        let response = try await registry.call(name: "speak", args: ["text": .string(text)])
        guard case .text(let body, _, _) = try #require(response.content.first) else {
            throw CocoaError(.coderInvalidValue)
        }
        return try JSONDecoder().decode(Reply.self, from: Data(body.utf8))
    }

    func startTake() async throws -> UUID {
        let take = try #require(appState.startRecording())
        #expect(
            await pollUntil { self.appState.activeTake?.id == take && self.appState.microphoneState == .ready },
            "the microphone never opened")
        return take
    }

    func tearDown() {
        settings.restore()
        isolated.removeFiles()
    }
}

private final class EvictionProbe: Sendable {
    let count = Mutex(0)
}
