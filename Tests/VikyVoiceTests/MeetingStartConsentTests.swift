import AppKit
import Foundation
import Synchronization
import Testing
import VikyEngineAppleMeeting
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting start consent", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct MeetingStartConsentTests {
    private var defaults: UserDefaults { SettingsPreferences.defaults }

    @Test("the idle widget offers meeting recording alongside dictation")
    func widgetMeetingStartIsAvailableWhileIdle() {
        let meeting = ConsentFixture()
        defer { meeting.removeFiles() }
        let titles = WidgetCommand.available(in: meeting.appState).map(\.title)
        #expect(Array(titles.prefix(2)) == ["Start recording", "Start meeting recording"])
        #expect(WidgetCommand.primary(in: meeting.appState) == .start)
    }

    @Test("widget menu requests consent only when needed and binds Stop to the selected meeting")
    func widgetMeetingMenuDispatch() async throws {
        let meeting = ConsentFixture()
        defer { meeting.removeFiles() }
        let coordinator = meeting.coordinator
        let controller = StatusWidgetController(appState: meeting.appState)
        let windowManager = WindowManager.shared
        defer {
            coordinator.cancelStart()
            _ = windowManager.consumeRequestedPane()
            _ = windowManager.consumeRequestedMeetingID()
        }
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(Keychain.set("synthetic", account: KeychainAccounts.openai))
            let start = try menuItem("Start meeting recording", on: controller)
            let lease = try await meeting.appState.acquireMeetingCaptureLease()
            try choose(start)
            #expect(coordinator.pendingStart == nil)
            await lease.release()

            let reviewID = UUID()
            let requestedID = UUID()
            coordinator.openMeetingID = reviewID
            windowManager.show(meeting: requestedID)
            #expect(windowManager.consumeRequestedPane() == .meetings)
            try choose(start)
            #expect(windowManager.consumeRequestedPane() == .meetings)
            #expect(windowManager.requestedMeetingID == requestedID)
            #expect(coordinator.openMeetingID == reviewID)
            try choose(start)
            #expect(windowManager.requestedPane == nil)
            #expect(coordinator.pendingStart != nil)
            #expect(meeting.sessionsMade == 0)
            coordinator.cancelStart()
            #expect(coordinator.pendingStart == nil)
            #expect(meeting.sessionsMade == 0)
            #expect(defaults.object(forKey: SettingsKeys.meetingConfirmedDisclosure) == nil)

            try choose(start)
            #expect(windowManager.consumeRequestedPane() == .meetings)
            await coordinator.confirmStart()?.value
            try await waitFor { coordinator.state == .recording }
            let firstID = try #require(coordinator.activeEntry?.id)
            let oldStop = try menuItem("Stop meeting", on: controller)
            #expect(WidgetCommand.primary(in: meeting.appState) == .pauseMeeting(firstID))
            try choose(start)
            #expect(windowManager.requestedPane == nil)
            #expect(coordinator.pendingStart == nil)
            try choose(oldStop)
            try await waitFor { coordinator.canRequestRecording }

            try choose(start)
            try choose(start)
            #expect(coordinator.pendingStart == nil)
            #expect(windowManager.requestedPane == nil)
            try await waitFor { coordinator.state == .recording }
            #expect(meeting.sessionsMade == 2)
            let secondID = try #require(coordinator.activeEntry?.id)
            #expect(secondID != firstID)
            #expect(oldStop.representedObject as? WidgetCommand == .stopMeeting(firstID))
            try choose(oldStop)
            await coordinator.stopRecording(firstID)
            #expect(coordinator.activeEntry?.id == secondID)
            #expect(coordinator.canStop)
            let currentStop = try menuItem("Stop meeting", on: controller)
            try choose(currentStop)
            try await waitFor { coordinator.canRequestRecording }

            defaults.set("synthetic-usb-mic", forKey: SettingsKeys.inputDeviceID)
            try choose(start)
            #expect(windowManager.consumeRequestedPane() == .meetings)
            #expect(coordinator.pendingStart != nil)
            #expect(meeting.sessionsMade == 2)
        }
    }

    @Test("widget menu reports preflight and background start failures without opening the window")
    func widgetMeetingMenuReportsFailures() async throws {
        let failure = EngineFailure(
            module: .stt, kind: .recoverable, code: "network", message: "private provider response")
        let meeting = ConsentFixture(startFailure: failure)
        let errors = WidgetCardCenter.shared
        errors.clearOnPreflightPass()
        defer {
            errors.clearOnPreflightPass()
            meeting.removeFiles()
        }
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
        let controller = StatusWidgetController(appState: meeting.appState)
        let start = try menuItem("Start meeting recording", on: controller)
        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            try choose(start)
            #expect(errors.errorCard?.fix == .settings(.apiKeys, focus: .apiKey(KeychainAccounts.openai)))
            #expect(meeting.coordinator.pendingStart == nil)
            #expect(meeting.sessionsMade == 0)

            #expect(Keychain.set("synthetic", account: KeychainAccounts.openai))
            MeetingStartConsent.remember(.current(speakerMemory: meeting.speakers.memoryEnabled))
            try choose(start)
            #expect(errors.errorCard == nil)
            try await waitFor { meeting.coordinator.state == .failed && meeting.coordinator.canRequestRecording }
            let card = try #require(errors.errorCard)
            #expect(card.title == "Couldn’t start meeting recording")
            #expect(card.raw.contains("private provider response") == false)
            #expect(WindowManager.shared.requestedPane == nil)
        }
    }

    private func menuItem(_ title: String, on controller: StatusWidgetController) throws -> NSMenuItem {
        _ = NSApplication.shared
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        return try #require(menu.items.first { $0.title == title })
    }

    private func choose(_ item: NSMenuItem) throws {
        let action = try #require(item.action)
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
    }

    private func waitFor(_ condition: @escaping @MainActor () -> Bool) async throws {
        try #require(await waitForObserved(within: .seconds(5), condition))
    }

    @Test("the first start asks, cancelling grants nothing, and an unchanged route then starts once without asking")
    func approvalCoversOnlyTheConfirmedRoute() async throws {
        let meeting = ConsentFixture()
        defer { meeting.removeFiles() }
        #expect(meeting.coordinator.start() == nil)
        #expect(meeting.coordinator.pendingStart != nil)
        meeting.coordinator.cancelStart()
        #expect(defaults.object(forKey: SettingsKeys.meetingConfirmedDisclosure) == nil)
        #expect(meeting.coordinator.start() == nil)
        await meeting.coordinator.confirmStart()?.value
        #expect(meeting.sessionsMade == 1)
        await meeting.coordinator.stop()

        let started = try #require(meeting.coordinator.start())
        #expect(meeting.coordinator.pendingStart == nil)
        #expect(meeting.coordinator.start() == nil)
        await started.value
        #expect(meeting.sessionsMade == 2)
        await meeting.coordinator.stop()
    }

    @Test("a changed route asks again before any capture", arguments: RouteChange.allCases)
    func changedRouteAsksAgain(change: RouteChange) async {
        let meeting = ConsentFixture()
        defer { meeting.removeFiles() }
        let keychain = InMemoryKeychain()
        Keychain.$backend.withValue(keychain) {
            Keychain.set("synthetic", account: KeychainAccounts.groq)
            change.prepare(defaults)
            MeetingStartConsent.remember(.current(speakerMemory: true))
            #expect(MeetingStartConsent.covers(.current(speakerMemory: true)))
            change.apply(defaults)
            if change == .memory { meeting.speakers.setMemoryEnabled(false) }
            #expect(meeting.coordinator.start() == nil)
            #expect(meeting.coordinator.pendingStart != nil)
        }
        #expect(meeting.sessionsMade == 0)
    }

    @Test("a missing, damaged or wrongly typed approval asks", arguments: ["", "1:", "0", "true"])
    func unusableApprovalAsks(stored: String) {
        let configuration = MeetingStartConfiguration.current(speakerMemory: true)
        #expect(!MeetingStartConsent.covers(configuration))
        MeetingStartConsent.remember(configuration)
        #expect(MeetingStartConsent.covers(configuration))
        for damaged in [stored, true] as [Any] {
            defaults.set(damaged, forKey: SettingsKeys.meetingConfirmedDisclosure)
            #expect(!MeetingStartConsent.covers(configuration))
        }
        defaults.removeObject(forKey: SettingsKeys.meetingConfirmedDisclosure)
        #expect(!MeetingStartConsent.covers(configuration))
    }

    @Test(
        "an endpoint carrying credentials is never shown, stored or remembered",
        arguments: [
            "https://owner:hunter2@speech.example.test/v1", "https://speech.example.test/v1?key=hunter2",
            "https://speech.example.test/v1#hunter2",
        ])
    func credentialsInEndpointAreNeverKept(endpoint: String) {
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("speech-model", forKey: SettingsKeys.meetingCustomModelID)
        defaults.set(endpoint, forKey: SettingsKeys.meetingCustomBaseURL)
        let configuration = MeetingStartConfiguration.current(speakerMemory: false)
        #expect(!configuration.consentMessage.contains("hunter2"))
        #expect(!configuration.consentMessage.contains("owner"))
        #expect(MeetingStartConsent.digest(of: configuration) == nil)
        MeetingStartConsent.remember(configuration)
        #expect(defaults.object(forKey: SettingsKeys.meetingConfirmedDisclosure) == nil)
        #expect(!MeetingStartConsent.covers(configuration))
    }

    @Test("the stored approval is a digest without the endpoint or model")
    func storedApprovalNamesNothing() throws {
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("private-model", forKey: SettingsKeys.meetingCustomModelID)
        defaults.set("https://speech.example.test/team-a", forKey: SettingsKeys.meetingCustomBaseURL)
        let configuration = MeetingStartConfiguration.current(speakerMemory: false)
        MeetingStartConsent.remember(configuration)
        let stored = try #require(defaults.string(forKey: SettingsKeys.meetingConfirmedDisclosure))
        #expect(stored.wholeMatch(of: /1:[0-9a-f]{64}/) != nil)
        #expect(configuration.consentMessage.contains("https://speech.example.test"))
    }

    @Test("turning speaker memory off while the notice is open shows the new notice instead of recording")
    func memoryChangeReopensTheNotice() async throws {
        let meeting = ConsentFixture()
        defer { meeting.removeFiles() }
        meeting.coordinator.start()
        #expect(meeting.coordinator.pendingStart?.consentMessage.contains("Voiceprints") == true)
        meeting.speakers.setMemoryEnabled(false)
        #expect(meeting.coordinator.confirmStart() == nil)
        #expect(meeting.sessionsMade == 0)
        #expect(defaults.object(forKey: SettingsKeys.meetingConfirmedDisclosure) == nil)
        #expect(meeting.coordinator.pendingStart?.consentMessage.contains("Voiceprints") == false)
        await meeting.coordinator.confirmStart()?.value
        #expect(meeting.sessionsMade == 1)
        await meeting.coordinator.stop()
    }

    @Test("forgetting or disabling memory after approval gives the session no known voices", arguments: [false, true])
    func staleMemoryNeverReachesTheSession(forgets: Bool) async throws {
        let meeting = ConsentFixture(labelling: true)
        defer { meeting.removeFiles() }
        let voice = MeetingSpeakerProfile(id: "voice-a", name: "Marta", embedding: [0.1, 0.2])
        try await meeting.speakers.reinforce([voice], observation: meeting.speakers.beginObservation())
        meeting.coordinator.start()
        let starting = try #require(meeting.coordinator.confirmStart())
        if forgets { try await meeting.speakers.forgetAll() } else { meeting.speakers.setMemoryEnabled(false) }
        await starting.value
        #expect(meeting.knownSpeakers == [[]])
        try await meeting.speakers.reinforce([voice], observation: nil)
        #expect(meeting.speakers.speakers.count == (forgets ? 0 : 1))
        await meeting.coordinator.stop()
    }

    enum RouteChange: String, CaseIterable, CustomTestStringConvertible {
        case provider, model, endpoint, microphone, cleanup, cleanupModel, summary, summaryProvider, memory, compression

        var testDescription: String { rawValue }

        func prepare(_ defaults: UserDefaults) {
            switch self {
            case .model, .compression:
                defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.meetingProvider)
                defaults.set("whisper-large-v3", forKey: SettingsKeys.meetingModel)
            case .endpoint:
                defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.meetingProvider)
                defaults.set("speech-model", forKey: SettingsKeys.meetingCustomModelID)
                defaults.set("https://one.example.test/v1", forKey: SettingsKeys.meetingCustomBaseURL)
            case .cleanupModel:
                defaults.set(true, forKey: SettingsKeys.meetingCleanupEnabled)
                defaults.set(TransformProviderKind.groq.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
                defaults.set("first", forKey: SettingsKeys.meetingCleanupModel)
            case .summaryProvider:
                defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
            default: break
            }
        }

        func apply(_ defaults: UserDefaults) {
            switch self {
            case .provider:
                defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
            case .model: defaults.set("whisper-large-v3-turbo", forKey: SettingsKeys.meetingModel)
            case .endpoint:
                defaults.set("https://two.example.test/v1", forKey: SettingsKeys.meetingCustomBaseURL)
            case .microphone: defaults.set("usb-microphone", forKey: SettingsKeys.inputDeviceID)
            case .cleanup: defaults.set(true, forKey: SettingsKeys.meetingCleanupEnabled)
            case .cleanupModel: defaults.set("second", forKey: SettingsKeys.meetingCleanupModel)
            case .summary: defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
            case .summaryProvider:
                defaults.set(TransformProviderKind.anthropic.rawValue, forKey: SettingsKeys.meetingSummaryProvider)
            case .memory: break
            case .compression:
                defaults.set(!SettingsDefaults.compressUploads, forKey: SettingsKeys.compressUploads)
            }
        }
    }
}

@MainActor
private final class ConsentFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "meeting-consent-\(UUID().uuidString)")
    let appState = AppState()
    let speakers: MeetingSpeakerStore
    let coordinator: MeetingCoordinator
    private let requests = ConsentRequests()

    init(labelling: Bool = false, startFailure: EngineFailure? = nil) {
        speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let requests = requests
        let labellingRoot = root
        coordinator = MeetingCoordinator(
            appState: appState, store: MeetingStore(rootURL: root), speakerStore: speakers,
            speakerPasses: .inertForTesting,
            makeSession: { _, _, _ in
                if let startFailure { throw startFailure }
                return ConsentSession(requests: requests)
            },
            resolveLabelling: { _ in
                guard labelling else { return nil }
                return MeetingLabellingModules(
                    diarizerRootDirectory: labellingRoot, embedderModelsDirectory: nil,
                    makeDecoder: { throw CancellationError() }, vocabulary: [])
            })
        appState.configureMeetingCoordinator(coordinator)
    }

    var sessionsMade: Int { requests.values.withLock { $0.count } }
    var knownSpeakers: [[String]] { requests.values.withLock { $0 } }
    func removeFiles() { try? FileManager.default.removeItem(at: root) }
}

private final class ConsentRequests: Sendable {
    let values = Mutex<[[String]]>([])
}

private actor ConsentSession: MeetingSessionProtocol {
    let requests: ConsentRequests
    private let eventsStream = AsyncStream<MeetingEvent>.makeStream()
    init(requests: ConsentRequests) { self.requests = requests }
    func events() async -> AsyncStream<MeetingEvent> { eventsStream.stream }
    func start(_ request: MeetingStartRequest) async throws {
        requests.values.withLock { $0.append(request.knownSpeakers.map(\.id)) }
        eventsStream.continuation.yield(.stateChanged(.recording))
    }
    func stop() async -> MeetingResult { MeetingResult(state: .completed, durationSeconds: 0, segments: []) }
    func cancel() async -> MeetingResult { MeetingResult(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        MeetingResult(state: .completed, durationSeconds: 0, segments: [])
    }
}
