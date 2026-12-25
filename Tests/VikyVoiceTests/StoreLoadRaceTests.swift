import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

/// A `Store` whose load can be held and released by the test, so we can prove a caller that awaits
/// `whenLoaded()` does not touch the store (e.g. read `snippets`) until the load has actually merged.
private final class ControllableStore: Store {
    var controlledSnippets: [Snippet] = []
    private let releaseStream: AsyncStream<Void>
    private let releaseContinuation: AsyncStream<Void>.Continuation
    private var blockedLoadTask: Task<Void, Never>?

    override init() {
        let (stream, cont) = AsyncStream.makeStream(of: Void.self)
        releaseStream = stream
        releaseContinuation = cont
        super.init(load: { Store.LoadedData(recordings: [], transformations: [], snippets: []) })
        blockedLoadTask = Task { for await _ in releaseStream { return } }
    }

    func releaseLoad() { releaseContinuation.yield(()) }

    override var snippets: [Snippet] {
        get { controlledSnippets }
        set { controlledSnippets = newValue }
    }

    override func whenLoaded() async { await blockedLoadTask?.value }
}

@MainActor
@Suite("Store-load race", IsolatedSettings())
struct StoreLoadRaceTests {
    @Test("startRecording's startTask awaits the store load before reading snippets")
    func startRecordingWaitsForStoreLoad() async throws {
        // A custom provider with a valid endpoint passes preflight so startRecording proceeds to
        // build its session (mirrors the other AppState startRecording tests).
        let defaults = SettingsPreferences.defaults
        let oldProvider = defaults.object(forKey: SettingsKeys.sttProvider)
        let oldBaseURL = defaults.object(forKey: SettingsKeys.customBaseURL)
        let oldCustomModel = defaults.object(forKey: SettingsKeys.customModelID)
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("http://127.0.0.1:9000/v1", forKey: SettingsKeys.customBaseURL)
        defaults.set("test-model", forKey: SettingsKeys.customModelID)
        defer {
            if let oldProvider {
                defaults.set(oldProvider, forKey: SettingsKeys.sttProvider)
            } else {
                defaults.removeObject(forKey: SettingsKeys.sttProvider)
            }
            if let oldBaseURL {
                defaults.set(oldBaseURL, forKey: SettingsKeys.customBaseURL)
            } else {
                defaults.removeObject(forKey: SettingsKeys.customBaseURL)
            }
            if let oldCustomModel {
                defaults.set(oldCustomModel, forKey: SettingsKeys.customModelID)
            } else {
                defaults.removeObject(forKey: SettingsKeys.customModelID)
            }
        }

        TestDataRoot.activate()
        let store = ControllableStore()
        let capturedConfig = Mutex<DictationConfig?>(nil)
        let appState = AppState(
            makeDictationSession: { config in
                capturedConfig.withLock { $0 = config }
                throw CancellationError()
            },
            store: store)
        store.controlledSnippets = [Snippet(triggers: ["acme"], expansion: "Acme Corporation")]

        appState.startRecording()
        // The startTask must be suspended on `store.whenLoaded()`; the session factory that reads the
        // snippet-derived config is not called until the load is released.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(capturedConfig.withLock { $0 } == nil, "session built before the store load resolved")

        store.releaseLoad()
        // With the load released, startTask reads the loaded snippets and builds the session. The
        // resume crosses several actor hops, so under a fully loaded parallel test run a fixed sleep
        // flakes — poll with a generous deadline instead (settles in one step when idle).
        for _ in 0..<300 where capturedConfig.withLock({ $0 }) == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(capturedConfig.withLock { $0?.hints.terms.contains("acme") } == true)
    }
}
