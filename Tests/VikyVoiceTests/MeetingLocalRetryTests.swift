import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
struct MeetingLocalRetryTests {
    private func interrupted() -> MeetingEntry {
        var entry = MeetingEntry(
            provider: MeetingProviderSnapshot(
                speechProvider: .groq, model: "whisper-large-v3-turbo", modelLabel: "Whisper Large v3 Turbo",
                language: "uk", vocabulary: ["Viky"]), state: .cancelled)
        entry.hasRecoveryAudio = true
        entry.hasMicrophoneAudio = true
        entry.hasSystemAudio = true
        entry.primaryTranscriptionComplete = false
        return entry
    }

    @Test func explicitLocalReplayKeepsSpeechHintsAndNeverFallsBackToGroq() throws {
        let entry = interrupted()
        let id = try #require(LocalModelStore.models.first?.id)
        let selected = try #require(entry.localReplayProvider(installed: [id]))
        #expect(selected.processesAudioLocally)
        #expect(selected.normalProvider == .local)
        #expect(selected.language == "uk")
        #expect(selected.vocabulary == ["Viky"])
        #expect(selected.model == id)
        #expect(entry.provider.normalProvider == .groq)
        #expect(entry.localReplayProvider(installed: []) == nil)
    }

    @Test func unverifiedReplayKeepsOriginalProviderAndWords() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        let original = interrupted()
        var entry = try await store.begin(provider: original.provider)
        entry.segments = [
            try #require(MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 2, text: "Kept"))
        ]
        try await store.persist(entry)
        var replay = entry
        replay.provider = MeetingProviderSnapshot(provider: .localParakeet)
        do {
            try await store.replaceReplay(
                replay, result: MeetingResult(state: .completed, durationSeconds: 2, segments: []),
                sources: [.microphone])
            Issue.record("A microphone-only retry cannot relabel a saved system transcript")
        } catch MeetingArchiveReplacement.CoverageError.unverified {
            #expect(store.entries.first?.provider == original.provider)
            #expect(store.entries.first?.segments == entry.segments)
        }
    }

    @Test func localRetryCannotSendRecoveredTextToCloudPostProcessing() {
        var entry = interrupted()
        let installed = Set(LocalModelStore.models.map(\.id))
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: false, cleanupProvider: .local, cleanupModel: "",
            summaryModelID: "cloud-summary", summaryProviderID: "external")
        #expect(entry.localReplayProvider(installed: installed) == nil)
        entry.processing = nil
        entry.hasRecoveryAudio = false
        #expect(entry.localReplayProvider(installed: installed) == nil)
    }
}
