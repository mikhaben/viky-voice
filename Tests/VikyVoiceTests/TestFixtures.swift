import Foundation
import Observation
import Testing
import VikyEngineAppleMeeting

@testable import VikyVoice

/// Redirects `Store`'s data root at a per-process temp directory so that nothing a test writes can
/// reach the user's real `~/Library/Application Support/com.mikeben.vikyvoice/`.
///
/// The redirect is process-global (tests run in parallel, so it cannot vary per test) and every
/// caller installs the same URL, which makes `activate()` idempotent and race-free. Per-test
/// isolation of the *history rows* comes from `IsolatedStore`, which gives each test its own JSON
/// sidecars on top of this root.
enum TestDataRoot {
    /// `Store` seeds the redirect itself from the test host's process name, so this is the same
    /// URL it already uses; `activate()` only asserts the seed took (a renamed test host would
    /// otherwise silently write into the real folder).
    static let url: URL =
        Store.testProcessDataRoot
        ?? FileManager.default.temporaryDirectory
        .appending(path: "viky-voice-tests-\(ProcessInfo.processInfo.processIdentifier)")

    static func activate() {
        TestWindowGuard.install()
        precondition(
            Store.appSupportDirectoryOverride == url,
            "the test data redirect is not active for process \(ProcessInfo.processInfo.processName)")
    }

    struct OutsideTestRoot: Error, CustomStringConvertible {
        let url: URL
        var description: String { "\(url.path) is outside the test data root \(TestDataRoot.url.path)" }
    }

    static func requireInside(_ candidate: URL) throws {
        let root = try canonicalComponents(of: url)
        let path = try canonicalComponents(of: candidate)
        guard path.count > root.count, Array(path.prefix(root.count)) == root else {
            throw OutsideTestRoot(url: candidate)
        }
    }

    private static func canonicalComponents(of target: URL) throws -> [String] {
        guard !target.pathComponents.contains(where: { $0 == "." || $0 == ".." }) else {
            throw OutsideTestRoot(url: target)
        }
        var existing = target
        var missingTail: [String] = []
        while (try? FileManager.default.attributesOfItem(atPath: existing.path)) == nil {
            guard existing.pathComponents.count > 1 else { throw OutsideTestRoot(url: target) }
            missingTail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        guard let resolved = realpath(existing.path, nil) else { throw OutsideTestRoot(url: target) }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved)).pathComponents + missingTail
    }

    static func fileCount(at url: URL) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.count ?? 0
    }
}

/// A `Store` whose three JSON sidecars live in a fresh temp directory and whose startup load
/// resolves empty — so a test's history is its own, never the user's and never a sibling test's.
/// Pair with `TestDataRoot.activate()`, which keeps the take audio out of the real folder too.
@MainActor
struct IsolatedStore {
    let directory: URL
    let store: Store

    init(snippets: [Snippet] = [], loadGate: SettlementLatch? = nil) {
        TestDataRoot.activate()
        directory = TestDataRoot.url.appending(path: "store-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = Store(load: {
            await loadGate?.wait()
            return Store.LoadedData(recordings: [], transformations: [], snippets: snippets)
        })
        store.recordingsFileOverride = directory.appending(path: "recordings.json")
        store.transformationsFileOverride = directory.appending(path: "transformations.json")
        store.snippetsFileOverride = directory.appending(path: "snippets.json")
    }

    func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
final class SettingsScratch {
    private let defaults: UserDefaults
    private var previous: [String: Any] = [:]
    private var wasAbsent: Set<String> = []

    init() {
        precondition(SettingsPreferences.suiteName != nil, "Add IsolatedSettings() to the test or suite")
        defaults = SettingsPreferences.defaults
    }

    func set(_ value: Any, for key: String) {
        capture(key)
        defaults.set(value, forKey: key)
    }

    /// Brings a key under this scratch's restore without writing it — for state a collaborator
    /// (rather than the test) mutates, such as `Store.activeTransformationID`.
    func capture(_ key: String) {
        guard previous[key] == nil, !wasAbsent.contains(key) else { return }
        if let existing = defaults.object(forKey: key) { previous[key] = existing } else { wasAbsent.insert(key) }
    }

    func restore() {
        for (key, value) in previous { defaults.set(value, forKey: key) }
        for key in wasAbsent { defaults.removeObject(forKey: key) }
        previous.removeAll()
        wasAbsent.removeAll()
    }

    /// The provider triple every injected-session test needs: a custom endpoint that is never
    /// actually reached, because the session itself is a stub.
    func useStubTranscriptionProvider() {
        set(STTProviderKind.custom.rawValue, for: SettingsKeys.sttProvider)
        set("http://127.0.0.1:9000/v1", for: SettingsKeys.customBaseURL)
        set("test-model", for: SettingsKeys.customModelID)
    }
}

/// A meeting coordinator that cannot reach the user's files or models: its speaker store lives
/// under `root`, live labelling never resolves, and the speaker passes load nothing.
@MainActor
func makeTestMeetingCoordinator(
    root: URL,
    appState: AppState = AppState(),
    store: MeetingStore,
    speakerStore: MeetingSpeakerStore? = nil,
    speakerPasses: MeetingSpeakerPasses = .inertForTesting,
    makeEnhancementRunner: (@MainActor (MeetingEnhancementProgressSink) -> any MeetingEnhancementRunning)? = nil,
    transcripts: MeetingTranscriptProjection = .swift,
    makeSession: @escaping MeetingAssembly.MakeSession
) -> MeetingCoordinator {
    MeetingCoordinator(
        appState: appState,
        store: store,
        speakerStore: speakerStore ?? MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
        speakerPasses: speakerPasses,
        makeEnhancementRunner: makeEnhancementRunner,
        assembly: MeetingAssembly(
            makeSession: makeSession, makeDecoder: MeetingAssembly.production.makeDecoder, transcripts: transcripts),
        resolveLabelling: { _ in nil })
}

extension MeetingCoordinator {
    convenience init(
        appState: AppState,
        store: MeetingStore,
        speakerStore: MeetingSpeakerStore,
        speakerPasses: MeetingSpeakerPasses = .production,
        makeEnhancementRunner: (@MainActor (MeetingEnhancementProgressSink) -> any MeetingEnhancementRunning)? = nil,
        makeSession: @escaping MeetingAssembly.MakeSession,
        resolveLabelling: (@MainActor (MeetingProviderSnapshot) async -> MeetingLabellingModules?)? = nil,
        summaryRunner: MeetingSummaryRunner? = nil
    ) {
        self.init(
            appState: appState, store: store, speakerStore: speakerStore, speakerPasses: speakerPasses,
            makeEnhancementRunner: makeEnhancementRunner,
            assembly: MeetingAssembly(
                makeSession: makeSession, makeDecoder: MeetingAssembly.production.makeDecoder, transcripts: .swift),
            resolveLabelling: resolveLabelling, summaryRunner: summaryRunner)
    }
}

extension MeetingSpeakerPasses {
    /// Models are never installed, so a pass that would label waits for them instead.
    static let inertForTesting = MeetingSpeakerPasses(
        diarizerInstalled: { false },
        label: { _, _, _ in throw CancellationError() },
        repairSeams: { segments, _, _, _ in segments })
}

@MainActor
extension MeetingCoordinator {
    func startWithConsentForTesting(speakerLabels: Bool = true) async {
        let settings = SettingsScratch()
        settings.set(MeetingProviderKind.localParakeet.rawValue, for: SettingsKeys.meetingProvider)
        settings.set(speakerLabels, for: SettingsKeys.meetingSpeakerLabels)
        settings.set(false, for: SettingsKeys.meetingCleanupEnabled)
        let started = start()
        settings.restore()
        await (started ?? confirmStart())?.value
    }
}

@MainActor
func waitForObserved(within deadline: Duration, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
    let end = ContinuousClock.now.advanced(by: deadline)
    while true {
        let signal = ObservedChangeSignal()
        let holds = withObservationTracking {
            condition()
        } onChange: {
            Task { @MainActor in signal.fire() }
        }
        if holds { return true }
        guard ContinuousClock.now < end else { return false }
        let timer = Task { @MainActor in
            try? await Task.sleep(until: end, clock: .continuous)
            signal.fire()
        }
        await signal.wait()
        timer.cancel()
    }
}

@MainActor
private final class ObservedChangeSignal {
    private var fired = false
    private var waiter: CheckedContinuation<Void, Never>?

    func fire() {
        fired = true
        waiter?.resume()
        waiter = nil
    }

    func wait() async {
        guard !fired else { return }
        await withCheckedContinuation { waiter = $0 }
    }
}

extension AppState {
    var settledTakeDiagnostics: String {
        "status=\(status) queuedProcessingCount=\(queuedProcessingCount) captureState=\(captureState) recordings=\(store.recordings.count)"
    }
}

struct IsolatedSettings: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        TestWindowGuard.install()
        guard testCase != nil else {
            try await function()
            return
        }
        try await withIsolatedSettings {
            try await TestWindowGuard.withActiveTestName(test.name) {
                try await function()
            }
            await MainActor.run {
                TestWindowGuard.expectNoVisibleWindows(context: test.name)
                TestWindowGuard.expectNoHostBoundaryViolations(context: test.name)
            }
        }
    }
}

func withIsolatedSettings<T>(
    isolation: isolated (any Actor)? = #isolation,
    _ operation: () async throws -> T
) async rethrows -> T {
    TestDataRoot.activate()
    let suite = TestDataRoot.url.appending(path: "settings-\(UUID().uuidString)").path
    return try await SettingsPreferences.$suiteName.withValue(suite) {
        let defaults = SettingsPreferences.defaults
        defer { defaults.removePersistentDomain(forName: suite) }
        return try await operation()
    }
}
