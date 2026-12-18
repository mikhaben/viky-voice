import Foundation
import Testing

@testable import VikyVoice

@Suite("Capture key reads", .serialized, IsolatedSettings())
@MainActor
struct CaptureKeyReadTests {
    @Test(
        "each take reads its provider key once before the microphone opens, and the next take reads it again",
        arguments: DictationRuntime.allCases)
    func oneReadPerTake(runtime: DictationRuntime) async throws {
        let fixture = try Fixture(runtime, keys: [.groq])
        defer { fixture.tearDown() }
        await Keychain.$backend.withValue(fixture.keychain) {
            for take in 1...2 {
                fixture.appState.startRecording()
                #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.microphoneState == .ready })
                #expect(fixture.sessionsStarted == take)
                #expect(fixture.keychain.calls == Array(repeating: "read groq", count: take))
                await fixture.appState.cancelDictation()
            }
            fixture.keychain.removeEverything()
            #expect(fixture.appState.startRecording() == nil)
            #expect(fixture.keychain.calls.last == "read groq")
            #expect(fixture.sessionsStarted == 2)
        }
    }

    @Test("a provider switched while the take is starting gets its own key", arguments: DictationRuntime.allCases)
    func switchedProvider(runtime: DictationRuntime) async throws {
        let settingsGate = SettlementLatch()
        let fixture = try Fixture(runtime, keys: [.groq, .elevenLabs], settingsGate: settingsGate)
        defer { fixture.tearDown() }
        await Keychain.$backend.withValue(fixture.keychain) {
            fixture.appState.startRecording()
            fixture.select(.elevenLabs)
            settingsGate.settle()
            #expect(await waitForObserved(within: .seconds(2)) { fixture.appState.microphoneState == .ready })
            #expect(fixture.keychain.calls == ["read groq", "read \(STTProviderKind.elevenLabs.keychainAccount)"])
            await fixture.appState.cancelDictation()
        }
    }

    @MainActor
    private final class Fixture {
        let keychain = InMemoryKeychain()
        private(set) var sessionsStarted = 0
        private(set) var appState: AppState!
        private let settings = SettingsScratch()

        init(
            _ runtime: DictationRuntime, keys: [STTProviderKind], settingsGate: SettlementLatch? = nil
        ) throws {
            TestDataRoot.activate()
            let assembly = try ScriptedMicrophone().assembly(runtime, makeSTT: runtime.makeProviderSTT)
            for provider in keys { keychain.seed("fixture-\(provider.rawValue)", account: provider.keychainAccount) }
            let store = Store(
                loadSettings: {
                    await settingsGate?.wait()
                    return ([], [])
                }, loadHistory: { [] })
            select(keys[0])
            appState = AppState(
                makeDictationSession: { [unowned self] config in
                    let session = try await DictationSessionFactory.make(config, assembly: assembly)
                    sessionsStarted += 1
                    return session
                },
                playSystemSound: { _ in }, captureDeliveryOrigin: { nil }, store: store)
        }

        func select(_ provider: STTProviderKind) {
            settings.set(provider.rawValue, for: SettingsKeys.sttProvider)
            settings.set(TranscriptionCatalog.defaultModel(for: provider), for: SettingsKeys.sttModel)
        }

        func tearDown() { settings.restore() }
    }
}
