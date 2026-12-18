import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Capture that opens with digital silence", .serialized, IsolatedSettings())
@MainActor
struct CaptureSilenceTests {
    @Test(
        "the take reads as starting until the first sound, and keeps every sample of the silence",
        arguments: DictationRuntime.allCases)
    func silenceIsNotRecording(runtime: DictationRuntime) async throws {
        let fixture = try Fixture(runtime)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        #expect(WidgetCommand.available(in: fixture.appState) == [.stop(take), .cancel(take)])

        for _ in 0..<3 { await fixture.deliver(0) }
        #expect(fixture.appState.presentationState == .starting)

        let quietestSample: Float = 1 / 8_388_608
        await fixture.deliver(quietestSample)
        #expect(fixture.appState.presentationState == .recording)
        await fixture.deliver(0)
        #expect(fixture.appState.presentationState == .recording)

        await fixture.deliver(0.1)
        #expect(fixture.appState.stopTake(take))
        #expect(await waitForObserved(within: .seconds(5)) { fixture.appState.status == .idle })
        let levels: [Float] = [0, 0, 0, quietestSample, 0, 0.1]
        let expected = levels.flatMap { [Float](repeating: $0, count: Fixture.buffer) }
        #expect(fixture.saved.withLock { $0 } == expected)
    }

    @Test("samples that are not numbers neither read as sound nor move the meter", arguments: DictationRuntime.allCases)
    func invalidLevelIsNotSound(runtime: DictationRuntime) async throws {
        let fixture = try Fixture(runtime)
        defer { fixture.tearDown() }
        _ = try await fixture.startTake()
        for invalid in [Float.nan, .infinity] {
            await fixture.deliver(invalid)
            #expect(fixture.appState.presentationState == .starting)
            #expect(fixture.appState.currentMicrophoneLevelDB == AudioLevelMath.unmeteredPeakLevel)
        }
        await fixture.deliver(0.1)
        #expect(fixture.appState.presentationState == .recording)
        await fixture.appState.cancelDictation()
    }

    @Test(
        "a muted microphone can be paused and resumed without ever reading as recording",
        arguments: DictationRuntime.allCases)
    func mutedMicrophonePauses(runtime: DictationRuntime) async throws {
        let fixture = try Fixture(runtime)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        await fixture.deliver(0)
        #expect(
            WidgetCommand.available(in: fixture.appState)
                == [.pause(take), .mute(take, muted: false), .stop(take), .cancel(take)])

        #expect(fixture.appState.pauseTake(take))
        #expect(
            WidgetCommand.available(in: fixture.appState)
                == [.resume(take), .mute(take, muted: false), .stop(take), .cancel(take)])
        #expect(fixture.appState.presentationState == .starting)
        #expect(fixture.appState.resumeTake(take))
        #expect(fixture.appState.presentationState == .starting)
        await fixture.deliver(0)
        #expect(fixture.appState.presentationState == .starting)
        await fixture.deliver(0.1)
        #expect(fixture.appState.presentationState == .recording)
        await fixture.appState.cancelDictation()
    }

    @Test("a muted microphone can be stopped or cancelled", arguments: DictationRuntime.allCases, [false, true])
    func mutedMicrophoneEnds(runtime: DictationRuntime, cancels: Bool) async throws {
        let fixture = try Fixture(runtime)
        defer { fixture.tearDown() }
        let take = try await fixture.startTake()
        for _ in 0..<10 { await fixture.deliver(0) }
        #expect(fixture.appState.presentationState == .starting)
        #expect(cancels ? fixture.appState.cancelTake(take) : fixture.appState.stopTake(take))
        #expect(await waitForObserved(within: .seconds(5)) { fixture.appState.status == .idle })

        let next = try await fixture.startTake()
        #expect(next != take)
        #expect(fixture.appState.presentationState == .starting)
        await fixture.deliver(0.1)
        #expect(fixture.appState.presentationState == .recording)
        await fixture.appState.cancelDictation()
    }

    @MainActor
    private final class Fixture {
        static let buffer = 1_600
        let saved = Mutex<[Float]>([])
        private(set) var appState: AppState!
        private let microphone = ScriptedMicrophone()
        private let isolated = IsolatedStore()
        private let settings = SettingsScratch()

        init(_ runtime: DictationRuntime) throws {
            let assembly = try microphone.assembly(runtime)
            settings.useStubTranscriptionProvider()
            settings.set(false, for: SettingsKeys.copyToClipboard)
            settings.set(false, for: SettingsKeys.pasteAtCursor)
            appState = AppState(
                makeDictationSession: { try await DictationSessionFactory.make($0, assembly: assembly) },
                writeTakeAudio: { [unowned self] samples, _ in saved.withLock { $0 = samples } },
                playSystemSound: { _ in }, captureDeliveryOrigin: { nil }, store: isolated.store)
        }

        func startTake() async throws -> UUID {
            let take = try #require(appState.startRecording())
            #expect(
                await waitForObserved(within: .seconds(2)) {
                    self.appState.activeTake?.id == take && self.appState.microphoneState == .ready
                })
            return take
        }

        func deliver(_ value: Float) async {
            microphone.deliver(Array(repeating: value, count: Self.buffer))
            try? await Task.sleep(for: .milliseconds(30))
        }

        func tearDown() {
            settings.restore()
            isolated.removeFiles()
        }
    }
}
