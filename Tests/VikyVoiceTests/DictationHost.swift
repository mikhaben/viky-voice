import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
final class ObservedDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    private let inner: any DictationSessionProtocol
    private let onCommand: @MainActor () -> Void

    init(
        _ inner: any DictationSessionProtocol, onCommand: @escaping @MainActor () -> Void = {},
        onEvent: @escaping @MainActor (EngineEvent) -> Void
    ) {
        self.inner = inner
        self.onCommand = onCommand
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        let source = inner.events
        Task { @MainActor in
            for await event in source {
                onEvent(event)
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    func boundInputDeviceUID() async -> String? { await inner.boundInputDeviceUID() }

    func send(_ command: EngineCommand) async {
        onCommand()
        await inner.send(command)
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { await inner.takeAudio(for: turn) }
    func setCapturePaused(_ paused: Bool) -> Bool { inner.setCapturePaused(paused) }
    func shutdown() async { await inner.shutdown() }
}

@MainActor
final class DictationHost {
    static let speech: Float = 0.25

    let microphone: ScriptedMicrophone
    let router = DictationRouter()
    private(set) var appState: AppState!
    private(set) var savedTakes: [[Float]] = []
    private var savedURLs: [URL] = []
    private let isolated: IsolatedStore
    private let settings = SettingsScratch()

    var history: [RecordingEntry] { isolated.store.recordings }
    var recordingsOnDisk: Int { savedURLs.count { FileManager.default.fileExists(atPath: $0.path) } }

    init(
        _ runtime: DictationRuntime, microphone: ScriptedMicrophone = ScriptedMicrophone(), keepsAudio: Bool = true,
        stt: any STTEngine, claimRoute: Bool = true,
        makeVoiceMonitor: (@MainActor (RustDictationRuntime) -> any VoiceMonitor)? = nil,
        onEvent: @escaping @MainActor (EngineEvent) -> Void = { _ in },
        onMakeSTT: @escaping @Sendable (DictationConfig) throws -> Void = { _ in },
        snippets: [Snippet] = [], settingsGate: SettlementLatch? = nil
    ) async throws {
        isolated = IsolatedStore(snippets: snippets, loadGate: settingsGate)
        let makeSTT: DictationAssembly.MakeSTT = { config in
            try onMakeSTT(config)
            return stt
        }
        self.microphone = microphone
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.deleteToTrash)
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        let rust = try microphone.rustRuntime(makeSTT: makeSTT)
        let assembly = try runtime == .rust ? rust.assembly : microphone.assembly(.swift, makeSTT: makeSTT)
        appState = AppState(
            makeDictationSession: { config in
                var policy = config.policy
                policy.retainTakeAudio = keepsAudio
                let config = DictationConfig(
                    provider: config.provider, model: config.model, inputDevice: config.inputDevice,
                    policy: policy, intent: config.intent)
                return ObservedDictationSession(
                    try await DictationSessionFactory.make(config, assembly: assembly), onEvent: onEvent)
            },
            makeVoiceMonitor: { makeVoiceMonitor?(rust) ?? VoiceActivityMonitor() },
            writeTakeAudio: { [unowned self] samples, url in
                try await TakeAudioFile.write(samples, to: url)
                await keep(samples, at: url)
            },
            playSystemSound: { _ in }, captureDeliveryOrigin: { nil },
            makeSTTEngine: { try assembly.makeSTT($0) },
            dictationRouter: router, store: isolated.store)
        if claimRoute {
            router.claim(clientLabel: "dictation host", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        }
        if settingsGate == nil { await isolated.store.whenLoaded() }
    }

    func start() async throws -> UUID {
        let take = try #require(appState.startRecording())
        #expect(
            await pollUntil { self.appState.activeTake?.id == take && self.appState.microphoneState == .ready },
            "the microphone never opened")
        return take
    }

    func speak(_ value: Float = DictationHost.speech, seconds: Int = 1) async {
        #expect(microphone.deliver(Array(repeating: value, count: seconds * 16_000)))
        #expect(await pollUntil { abs(self.appState.currentMicrophoneLevelDB - 20 * log10(value)) < 0.5 })
    }

    func stop(_ take: UUID) async {
        #expect(appState.stopTake(take))
        #expect(await pollUntil { self.appState.captureState == .idle }, "the take never left capture")
    }

    func settle() async {
        #expect(await pollUntil { self.appState.status == .idle }, "the take never settled")
    }

    func tearDown() {
        router.release(reason: .released)
        settings.restore()
        isolated.removeFiles()
        for url in savedURLs { try? FileManager.default.removeItem(at: url) }
    }

    private func keep(_ samples: [Float], at url: URL) {
        savedTakes.append(samples)
        savedURLs.append(url)
    }
}
