import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting speaker memory approval", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct MeetingSpeakerMemoryTests {
    @Test(
        "a deferred meeting uses speaker memory only when its start approved it and it is still on",
        arguments: MemoryChoice.allCases, LabelPass.allCases)
    func deferredPassFollowsTheApprovedChoice(choice: MemoryChoice, pass: LabelPass) async throws {
        let meeting = try await SpeakerMemoryFixture(memoryAtStart: choice.atStart)
        defer { meeting.removeFiles() }
        try await meeting.record(changingMemoryTo: choice.afterStart, modelsInstalled: pass == .atStop)
        switch pass {
        case .atStop: break
        case .afterInstall: await meeting.installModels()
        case .afterRelaunch: try await meeting.relaunchWithModels()
        }
        try await meeting.expectLabelled(remembering: choice.atStart && choice.afterStart)
    }

    @Test("a meeting saved without a speaker memory choice is labelled but never matched or remembered")
    func unrecordedChoiceIsNotApproval() async throws {
        let meeting = try await SpeakerMemoryFixture(memoryAtStart: true)
        defer { meeting.removeFiles() }
        try await meeting.record(changingMemoryTo: true, modelsInstalled: false)
        try meeting.removeSavedMemoryChoice()
        try await meeting.relaunchWithModels()
        try await meeting.expectLabelled(remembering: false)
    }

    enum MemoryChoice: String, CaseIterable, CustomTestStringConvertible {
        case enabledLater, approved, disabledLater

        var testDescription: String { rawValue }
        var atStart: Bool { self != .enabledLater }
        var afterStart: Bool { self != .disabledLater }
    }

    enum LabelPass: String, CaseIterable, CustomTestStringConvertible {
        case atStop, afterInstall, afterRelaunch

        var testDescription: String { rawValue }
    }
}

@MainActor
private final class SpeakerMemoryFixture {
    private let root = FileManager.default.temporaryDirectory.appending(
        path: "meeting-speaker-memory-\(UUID().uuidString)")
    private let passes = MemoryPasses()
    private var store: MeetingStore
    private var speakers: MeetingSpeakerStore
    private var coordinator: MeetingCoordinator

    init(memoryAtStart: Bool) async throws {
        let model = try #require(LocalModelStore.models.first { $0.engine != .parakeet })
        let defaults = SettingsPreferences.defaults
        defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(model.id, forKey: SettingsKeys.meetingModel)
        defaults.set(false, forKey: SettingsKeys.meetingCleanupEnabled)
        store = MeetingStore(rootURL: root)
        speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"), memoryEnabled: true)
        coordinator = Self.makeCoordinator(root: root, store: store, speakers: speakers, passes: passes)
        try await speakers.reinforce([MemoryPasses.storedVoice], observation: speakers.beginObservation())
        speakers.setMemoryEnabled(memoryAtStart)
    }

    func record(changingMemoryTo memory: Bool, modelsInstalled: Bool) async throws {
        passes.setInstalled(modelsInstalled)
        #expect(coordinator.start() == nil)
        let notice = try #require(coordinator.pendingStart)
        #expect(notice.provider.requiresArchive)
        #expect(notice.consentMessage.contains("Voiceprints") == speakers.memoryEnabled)
        await coordinator.confirmStart()?.value
        speakers.setMemoryEnabled(memory)
        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()
        if !modelsInstalled { #expect(store.entries.first?.enhancement == .awaitingModels) }
    }

    func installModels() async {
        passes.setInstalled(true)
        await coordinator.runAwaitingPasses()
        await coordinator.waitForEnhancementsForTesting()
    }

    func relaunchWithModels() async throws {
        passes.setInstalled(true)
        store = MeetingStore(rootURL: root)
        speakers = MeetingSpeakerStore(
            fileURL: root.appending(path: "speakers.json"), memoryEnabled: speakers.memoryEnabled)
        try await speakers.load()
        coordinator = Self.makeCoordinator(root: root, store: store, speakers: speakers, passes: passes)
        await coordinator.load()
        await coordinator.waitForEnhancementsForTesting()
    }

    func removeSavedMemoryChoice() throws {
        let entry = try #require(store.entries.first)
        let url = store.directory(for: entry.id).appending(path: "meeting.json")
        var saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var processing = try #require(saved["processing"] as? [String: Any])
        processing.removeValue(forKey: "speakerMemory")
        saved["processing"] = processing
        try JSONSerialization.data(withJSONObject: saved).write(to: url)
    }

    func expectLabelled(remembering: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let entry = try #require(store.entries.first, sourceLocation: sourceLocation)
        #expect(entry.enhancement == .done, sourceLocation: sourceLocation)
        #expect(entry.segments.map(\.speakerID) == [MemoryPasses.newVoice.id], sourceLocation: sourceLocation)

        #expect(passes.requests.count == 1, sourceLocation: sourceLocation)
        let request = try #require(passes.requests.first, sourceLocation: sourceLocation)
        #expect(
            request.knownSpeakers.map(\.id) == (remembering ? [MemoryPasses.storedVoice.id] : []),
            sourceLocation: sourceLocation)
        if !remembering { #expect(request.embedderModelsDirectory == nil, sourceLocation: sourceLocation) }

        let saved = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"), memoryEnabled: true)
        try await saved.load()
        let samples = Dictionary(uniqueKeysWithValues: saved.speakers.map { ($0.id, $0.sampleCount) })
        #expect(
            samples
                == (remembering
                    ? [MemoryPasses.storedVoice.id: 2, MemoryPasses.newVoice.id: 1]
                    : [MemoryPasses.storedVoice.id: 1]),
            sourceLocation: sourceLocation)
    }

    func removeFiles() { try? FileManager.default.removeItem(at: root) }

    private static func makeCoordinator(
        root: URL, store: MeetingStore, speakers: MeetingSpeakerStore, passes: MemoryPasses
    ) -> MeetingCoordinator {
        makeTestMeetingCoordinator(root: root, store: store, speakerStore: speakers, speakerPasses: passes.passes) {
            _, _, _ in MemorySession()
        }
    }
}

private final class MemoryPasses: Sendable {
    static let storedVoice = MeetingSpeakerProfile(id: "stored-voice", name: "Marta", embedding: [0.6, 0.8])
    static let newVoice = MeetingSpeakerProfile(id: "new-voice", embedding: [1, 0])

    private let installed = Mutex(false)
    private let received = Mutex<[MeetingEnhancementRequest]>([])

    var requests: [MeetingEnhancementRequest] { received.withLock { $0 } }
    func setInstalled(_ value: Bool) { installed.withLock { $0 = value } }

    var passes: MeetingSpeakerPasses {
        MeetingSpeakerPasses(
            diarizerInstalled: { self.installed.withLock { $0 } },
            label: { request, _, _ in
                self.received.withLock { $0.append(request) }
                let segment = MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 1, text: "labelled words",
                    speakerID: Self.newVoice.id)
                return MeetingEnhancementResult(
                    segments: [segment].compactMap { $0 }, speakers: [Self.storedVoice, Self.newVoice])
            },
            repairSeams: { segments, _, _, _ in segments })
    }
}

private actor MemorySession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {
        try writeMeetingPlaybackCAF(to: request.systemAudioURL)
    }
    func stop() async -> MeetingResult {
        let segment = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "deferred words")
        return MeetingResult(
            state: .completed, durationSeconds: 1, segments: [segment].compactMap { $0 },
            archiveContainsFrames: [.system: true])
    }
    func cancel() async -> MeetingResult { MeetingResult(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        MeetingResult(state: .partial, durationSeconds: 0, segments: [])
    }
}
