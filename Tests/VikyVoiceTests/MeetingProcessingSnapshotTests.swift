import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting processing snapshot", .serialized, IsolatedSettings())
struct MeetingProcessingSnapshotTests {
    @Test("meeting snapshot decodes provider and language from AppStorage raw strings")
    func appStorageRawValuesSelectTheActualProviderAndLanguage() {
        let settings = SettingsScratch()
        settings.set(MeetingProviderKind.openAIRealtime.rawValue, for: SettingsKeys.meetingProvider)
        settings.set(LanguageHint.fr.rawValue, for: SettingsKeys.languageHint)
        defer { settings.restore() }
        let snapshot = MeetingEngineFactory.snapshot()
        #expect(snapshot.provider == .openAIRealtime)
        #expect(snapshot.language == "fr")
    }

    @Test(
        "confirmation consumes one Start and uses the displayed provider and processing despite later settings changes")
    func confirmationStartsOnlyTheDisplayedProcessingOnce() async throws {
        let settings = SettingsScratch()
        settings.set(MeetingProviderKind.localParakeet.rawValue, for: SettingsKeys.meetingProvider)
        settings.set(false, for: SettingsKeys.meetingSpeakerLabels)
        settings.set(false, for: SettingsKeys.meetingCleanupEnabled)
        defer { settings.restore() }
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let calls = SnapshotSessionCalls()
        let coordinator = MeetingCoordinator(
            appState: appState, store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting,
            makeSession: { snapshot, _, _ in
                calls.append(snapshot)
                return SnapshotSession()
            }, resolveLabelling: { _ in nil })

        coordinator.start()
        let displayed = try #require(coordinator.pendingStart)
        #expect(displayed.provider.provider == .localParakeet)
        #expect(displayed.processing.speakerLabels == true)
        #expect(displayed.consentMessage.contains("all Mac system audio"))
        #expect(calls.snapshots.isEmpty)
        settings.set(MeetingProviderKind.openAIRealtime.rawValue, for: SettingsKeys.meetingProvider)
        settings.set(true, for: SettingsKeys.meetingSpeakerLabels)
        let starting = try #require(coordinator.confirmStart())
        #expect(coordinator.confirmStart() == nil)
        await starting.value
        #expect(calls.snapshots == [displayed.provider])
        #expect(appState.isMeetingCaptureLeased)
        await coordinator.stop()
        #expect(store.entries.first?.processing == displayed.processing)
        #expect(store.entries.first?.enhancement == .unsupported)
        #expect(appState.isMeetingCaptureLeased == false)
    }

    @Test("a delayed pass after relaunch uses consented cleanup, never current settings", arguments: [false, true])
    func relaunchPreservesCleanupChoice(enabled: Bool) async throws {
        let settings = SettingsScratch()
        settings.set(!enabled, for: SettingsKeys.meetingCleanupEnabled)
        settings.set(TransformProviderKind.openai.rawValue, for: SettingsKeys.meetingCleanupProvider)
        settings.set("different-model", for: SettingsKeys.meetingCleanupModel)
        settings.set(true, for: SettingsKeys.meetingSpeakerLabels)
        defer { settings.restore() }
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .completed
        entry.primaryTranscriptionComplete = true
        entry.enhancement = .pending
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: false, cleanupEnabled: enabled, cleanupProvider: .groq, cleanupModel: "consented-model")
        entry.segments = [
            try #require(
                MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "Original words"))
        ]
        try await store.persist(entry)
        try FileManager.default.removeItem(at: store.directory(for: entry.id).appending(path: ".recording"))
        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        let pending = try #require(reloaded.entries.first)
        #expect(pending.processing == entry.processing)
        let calls = SnapshotPolishCalls()
        let runner = MeetingEnhancementRunner(
            progressSink: MeetingEnhancementProgressSink { _, _ in }, passes: .inertForTesting,
            polish: { _, provider, model, _ in
                calls.append(MeetingCleanupConfiguration(provider: provider, model: model))
                return .empty
            })
        _ = await runner.run(
            entry: pending, store: reloaded,
            speakers: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")))
        #expect(
            calls.configurations
                == (enabled ? [MeetingCleanupConfiguration(provider: .groq, model: "consented-model")] : []))
        #expect(reloaded.entries.first?.segments == entry.segments)
    }

    @Test("older meetings decode without a snapshot and never infer cloud cleanup consent")
    func legacyDecodeDoesNotAuthorizeNewCloudProcessing() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .openAIRealtime))
        entry.state = .completed
        entry.enhancement = .pending
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var object = try #require(JSONSerialization.jsonObject(with: encoder.encode(entry)) as? [String: Any])
        object.removeValue(forKey: "processing")
        try JSONSerialization.data(withJSONObject: object).write(
            to: store.directory(for: entry.id).appending(path: "meeting.json"))
        try FileManager.default.removeItem(at: store.directory(for: entry.id).appending(path: ".recording"))
        let reloaded = MeetingStore(rootURL: root)
        await reloaded.load()
        let pending = try #require(reloaded.entries.first)
        #expect(pending.processing == nil)
        #expect(pending.effectiveProcessing.cleanupEnabled == false)
        #expect(pending.effectiveProcessing.speakerLabels == false)
        let calls = SnapshotPolishCalls()
        let runner = MeetingEnhancementRunner(
            progressSink: MeetingEnhancementProgressSink { _, _ in }, passes: .inertForTesting,
            polish: { _, provider, model, _ in
                calls.append(MeetingCleanupConfiguration(provider: provider, model: model))
                return .empty
            })
        _ = await runner.run(
            entry: pending, store: reloaded,
            speakers: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")))
        #expect(calls.configurations.isEmpty)
    }

    @Test("cloud consent discloses extra turn uploads and optional cleanup as actually configured")
    func cloudDisclosureMatchesProcessing() {
        let configuration = MeetingStartConfiguration(
            provider: MeetingProviderSnapshot(provider: .openAIRealtime), microphone: .systemDefault,
            processing: MeetingProcessingSnapshot(
                speakerLabels: true, cleanupEnabled: true, cleanupProvider: .anthropic, cleanupModel: "consented-model")
        )
        #expect(configuration.consentMessage.contains("Each speaker turn"))
        #expect(configuration.consentMessage.contains("Anthropic"))
        #expect(configuration.consentMessage.contains("consented-model"))
        #expect(configuration.consentMessage.contains("until you delete"))
    }

    @Test(
        "retry discloses both saved text recipients independently of the speech route",
        arguments: [MeetingProviderKind.localParakeet, .openAIRealtime])
    func retryDisclosesSavedTextRecipients(kind: MeetingProviderKind) {
        var entry = MeetingEntry(provider: MeetingProviderSnapshot(provider: kind), state: .partial)
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: true, cleanupProvider: .groq, cleanupModel: "cleanup-model",
            summaryModelID: "summary-model", summaryProviderID: TransformProviderKind.anthropic.rawValue)

        let message = entry.retryConfirmationMessage(onDeviceProvider: nil)

        #expect(message.contains("Transcript text may be sent to Groq (cleanup-model) for cleanup."))
        #expect(message.contains("Transcript text may be sent to Anthropic (summary-model) for a summary."))
        #expect(message.contains("transcribes all retained audio on this Mac") == kind.processesAudioLocally)
        #expect(message.contains("may incur charges") == !kind.processesAudioLocally)
    }

    @Test("retry names the saved custom origin without exposing request URL components")
    func retryDisclosesOnlyCustomOrigin() throws {
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "speech.example.test"
        endpoint.port = 8443
        endpoint.user = "private-user"
        endpoint.password = "private-password"
        endpoint.path = "/private-path"
        endpoint.query = "route=private-query"
        endpoint.fragment = "private-fragment"
        let provider = MeetingProviderSnapshot(
            speechProvider: .custom, model: "speech-model", modelLabel: "Speech model", language: nil, vocabulary: [],
            customBaseURL: try #require(endpoint.string))
        let entry = MeetingEntry(provider: provider, state: .partial)

        let message = entry.retryConfirmationMessage(onDeviceProvider: nil)

        #expect(message.contains("https://speech.example.test:8443"))
        #expect(message.contains("private-") == false)
    }

    @Test("retry only describes an on-device alternative when it is offered")
    func retryDisclosesOnlyOfferedRoute() {
        var entry = MeetingEntry(provider: MeetingProviderSnapshot(provider: .openAIRealtime), state: .partial)
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "unused-model",
            summaryProviderID: TransformProviderKind.anthropic.rawValue)
        let local = MeetingProviderSnapshot(provider: .localParakeet)

        let originalOnly = entry.retryConfirmationMessage(onDeviceProvider: nil)
        let withLocalOption = entry.retryConfirmationMessage(onDeviceProvider: local)

        #expect(originalOnly.contains(local.modelLabel) == false)
        #expect(withLocalOption.contains("\(local.modelLabel) keeps audio and text on this Mac"))
        #expect(withLocalOption.contains("Groq") == false)
        #expect(withLocalOption.contains("Anthropic") == false)
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "meeting-consent-\(UUID().uuidString)")
    }
}

private final class SnapshotSessionCalls: Sendable {
    private let value = Mutex<[MeetingProviderSnapshot]>([])
    var snapshots: [MeetingProviderSnapshot] { value.withLock { $0 } }
    func append(_ snapshot: MeetingProviderSnapshot) { value.withLock { $0.append(snapshot) } }
}

private final class SnapshotPolishCalls: Sendable {
    private let value = Mutex<[MeetingCleanupConfiguration]>([])
    var configurations: [MeetingCleanupConfiguration] { value.withLock { $0 } }
    func append(_ configuration: MeetingCleanupConfiguration) { value.withLock { $0.append(configuration) } }
}

private actor SnapshotSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult { MeetingResult(state: .completed, durationSeconds: 0, segments: []) }
    func cancel() async -> MeetingResult { MeetingResult(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        MeetingResult(state: .completed, durationSeconds: 0, segments: [])
    }
}
