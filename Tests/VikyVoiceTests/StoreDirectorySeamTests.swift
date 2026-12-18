import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Store data-root seam", IsolatedSettings())
struct StoreDirectorySeamTests {
    @MainActor
    @Test("overlapping takes resolve their own recordings preference")
    func overlappingRecordingsPreferences() async {
        let first = TestDataRoot.url.appending(path: "first-recordings")
        let second = TestDataRoot.url.appending(path: "second-recordings")
        let ready = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        defer {
            ready.continuation.finish()
            resume.continuation.finish()
        }

        let firstResolution = Task {
            await withIsolatedSettings {
                SettingsPreferences.defaults.set(first.path, forKey: SettingsKeys.recordingsPath)
                ready.continuation.yield(())
                for await _ in resume.stream { break }
                return Store.recordingsDirectory.path
            }
        }
        for await _ in ready.stream { break }
        await withIsolatedSettings {
            SettingsPreferences.defaults.set(second.path, forKey: SettingsKeys.recordingsPath)
            resume.continuation.yield(())
            #expect(await firstResolution.value == first.path)
            #expect(Store.recordingsDirectory.path == second.path)
        }
    }

    @Test("the override redirects the data root and everything derived from it")
    func overrideRedirectsDerivedPaths() {
        TestDataRoot.activate()

        #expect(Store.appSupportDirectory == TestDataRoot.url)
        #expect(Store.defaultRecordingsDirectory == TestDataRoot.url.appending(path: "Recordings"))
        #expect(AppDataLocations.modelsDirectory.path.hasPrefix(TestDataRoot.url.path))
    }

    @MainActor
    @Test("a custom recordings path still wins over the redirected default")
    func customRecordingsPathStillWins() {
        TestDataRoot.activate()
        let settings = SettingsScratch()
        defer { settings.restore() }
        let custom = FileManager.default.temporaryDirectory.appending(path: "viky-custom-\(UUID())")
        settings.set(custom.path, for: SettingsKeys.recordingsPath)

        #expect(Store.recordingsDirectory.path == custom.path)
    }

    @MainActor
    @Test("a full injected take bypasses the user data-root resolver")
    func injectedTakeBypassesUserDataRoot() async throws {
        let sentinel = TestDataRoot.url.appending(path: "unused-user-root-\(UUID().uuidString)")
        let userDataRootReads = Mutex(0)
        let sentinelResolver: @Sendable () -> URL = {
            userDataRootReads.withLock { $0 += 1 }
            return sentinel
        }
        try await Store.$userDataRoot.withValue(sentinelResolver) {
            try await runInjectedTake()
        }
        #expect(userDataRootReads.withLock { $0 } == 0)
        #expect(!FileManager.default.fileExists(atPath: sentinel.path))
    }

    @MainActor
    private func runInjectedTake() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.soundsEnabled)
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)

        let session = SeamProbeSession()
        let writtenURL = Mutex<URL?>(nil)
        let appState = AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try TestDataRoot.requireInside(url)
                writtenURL.withLock { $0 = url }
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x07]).write(to: url)
            },
            store: fixture.store)
        await appState.store.whenLoaded()
        try #require(appState.startRecording() != nil)
        try #require(await waitForObserved(within: .seconds(2)) { appState.microphoneState == .ready })
        session.emitCompleted("hello")
        let settled = await waitForObserved(within: .seconds(10)) {
            !appState.store.recordings.isEmpty && appState.status == .idle
        }
        try #require(settled, "\(appState.settledTakeDiagnostics)")

        #expect(appState.store.recordings.count == 1)
        let written = try #require(writtenURL.withLock { $0 })
        #expect(written.deletingLastPathComponent().path == TestDataRoot.url.appending(path: "Recordings").path)
        #expect(FileManager.default.fileExists(atPath: written.path))
        try FileManager.default.removeItem(at: written)
    }
}

@MainActor
private final class SeamProbeSession: DictationSessionProtocol {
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
        case .startTurn: continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn: continuation.yield(.sessionState(.transcribing))
        default: break
        }
    }

    func emitCompleted(_ text: String) {
        continuation.yield(
            .turnCompleted(
                turn: 1, transcript: STTResult(text: text, state: .final), timing: TurnTiming()))
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { samples }
    func shutdown() async { continuation.finish() }
}
