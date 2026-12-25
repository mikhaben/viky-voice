import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

private let echo = "q7 echoed https://user:pass@host.example/v1?token=abc123; Marta said the launch slips"

private func expectNoEcho(_ texts: [String?], sourceLocation: SourceLocation = #_sourceLocation) {
    let shown = texts.compactMap { $0 }.joined(separator: "\n")
    for part in ["q7", "echoed", "user:pass", "host.example", "abc123", "Marta", "launch"] {
        #expect(!shown.contains(part), "shown as \(shown)", sourceLocation: sourceLocation)
    }
}

@MainActor
private func shownTexts(for entry: MeetingEntry, attempt: MeetingRetryAttempt? = nil) -> [String?] {
    let failure = MeetingUIProjection.failure(for: entry, attempt: attempt)
    let notices = MeetingUIProjection.notices(for: entry, attempt: attempt)
    return [failure?.message, MeetingUIProjection.issue(for: entry), entry.displayedErrorMessage]
        + (failure?.details ?? []) + notices.map(\.text) + notices.flatMap(\.details)
}

@MainActor
@Suite("Meeting diagnostics", .serialized, .timeLimit(.minutes(1)), IsolatedSettings())
struct MeetingDiagnosticsTests {
    @Test(
        "a provider's reply never reaches the saved meeting, and its status stays actionable", arguments: [true, false])
    func providerReplyIsNotSaved(hasText: Bool) async throws {
        let store = MeetingStore(rootURL: root())
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .openAIRealtime))
        let segments = try hasText ? [segment()] : []
        try await store.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 60, segments: segments,
                sourceFailures: [
                    .system: failure(.stt, "http-429"), .microphone: failure(.session, "meeting-source-failed"),
                ],
                laneOutcomes: [.system: .truncated, .microphone: .truncated]))

        let saved = try #require(store.entries.first)
        expectNoEcho([try savedText(store, entry.id)] + shownTexts(for: saved))
        let details =
            MeetingUIProjection.failure(for: saved)?.details
            ?? MeetingUIProjection.notices(for: saved).flatMap(\.details)
        #expect(details.contains("Server error 429. The provider’s rate limit was reached."))
    }

    @Test("details saved by an earlier version are replaced, keeping the app's own status and every Retry")
    func savedProviderTextIsNotShown() {
        let own = "Audio was not kept because only 1.4 GB was free. Viky needs 2 GB."
        var entry = MeetingEntry(provider: MeetingProviderSnapshot(provider: .openAIRealtime), state: .completed)
        entry.durationSeconds = 60
        entry.primaryTranscriptionComplete = true
        entry.segments = [try? segment()].compactMap { $0 }
        entry.enhancement = .failed
        entry.errorMessage = "\(own); \(echo)"
        entry.playbackErrorMessage = echo
        entry.enhancementErrorMessage = echo
        entry.cleanupResolution = .failed(sourceHash: "x", message: "Server error 401: \(echo)")

        let notices = MeetingUIProjection.notices(for: entry)
        expectNoEcho(shownTexts(for: entry))
        #expect(notices.map(\.subject) == [.capture, .labels, .playback, .cleanup])
        #expect(notices.map(\.action) == [nil, .retryLabels, nil, .retryCleanup])
        #expect(notices.first?.text == own)
        #expect(
            notices.last?.details == [
                "Server error 401. The provider rejected the API key. Check the key and try again."
            ])

        entry.segments = []
        entry.state = .partial
        entry.primaryTranscriptionComplete = false
        entry.hasRecoveryAudio = true
        let attempt = MeetingRetryAttempt(error: echo)
        expectNoEcho(shownTexts(for: entry, attempt: attempt))
        #expect(MeetingUIProjection.failure(for: entry, attempt: attempt)?.canRetry == true)
        #expect(MeetingUIProjection.failure(for: entry, attempt: attempt)?.details.contains(own) == true)
    }

    @Test("an error during or before capture reaches the coordinator without the provider's words")
    func coordinatorErrorIsSafe() async throws {
        let store = MeetingStore(rootURL: root())
        let coordinator = makeTestMeetingCoordinator(root: root(), store: store) { _, _, _ in
            throw failure(.stt, "http-401")
        }
        coordinator.handleForTesting(.failure(source: .system, failure(.stt, "stt-realtime-failed")))
        #expect(coordinator.lastError?.isEmpty == false)
        expectNoEcho([coordinator.lastError])

        await coordinator.startWithConsentForTesting()
        let saved = try #require(store.entries.first)
        #expect(saved.errorMessage == coordinator.lastError)
        #expect(coordinator.lastError?.contains("API key") == true)
        expectNoEcho([coordinator.lastError, try savedText(store, saved.id)] + shownTexts(for: saved))
    }

    @Test(
        "capture startup help survives meeting redaction without exposing engine details",
        arguments: [
            ("meeting-process-object-unavailable", MeetingAudioSource.system, "Quit and reopen Viky Voice"),
            ("mic-permission-timeout", .microphone, "Privacy & Security → Microphone"),
            ("input-lid-closed", .microphone, "Open the lid"),
        ])
    func captureStartupHelpSurvivesRedaction(code: String, source: MeetingAudioSource, remediation: String) {
        let error = failure(.audioInput, code)
        let live = MeetingDiagnostics.text(forFailure: error, source: source)
        #expect(live.contains(remediation))
        #expect(MeetingDiagnostics.text(for: error) == live)
        let saved = MeetingDiagnostics.texts(in: "\(live); \(echo)")
        #expect(saved == [live])
        expectNoEcho([live])
    }

    @Test("labels, cleanup and summary keep the provider's words off disk and off screen")
    func laterPassesAreSafe() async throws {
        let store = MeetingStore(rootURL: root())
        var entry = try await store.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            processing: MeetingProcessingSnapshot(
                speakerLabels: true, cleanupEnabled: true, cleanupProvider: .groq, cleanupModel: "m",
                summaryModelID: "m", summaryProviderID: TransformProviderKind.groq.rawValue))
        entry.state = .completed
        entry.primaryTranscriptionComplete = true
        entry.enhancement = .pending
        entry.hasSystemAudio = true
        entry.segments = [try segment()]
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try await store.persist(entry)
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true }, label: { _, _, _ in throw HTTPError.server(500, echo) },
            repairSeams: { segments, _, _, _ in segments })
        let labelled = await MeetingEnhancementRunner(
            progressSink: .init { _, _ in }, passes: passes,
            polish: { segments, provider, model, vocabulary in
                await MeetingTranscriptPolisher.run(
                    segments: segments, provider: provider, model: model, vocabulary: vocabulary,
                    complete: { _, _ in throw HTTPError.server(403, echo) })
            }
        ).run(entry: entry, store: store, speakers: MeetingSpeakerStore(fileURL: root().appending(path: "s.json")))
        #expect(labelled.enhancement == .failed)
        #expect(labelled.enhancementErrorMessage?.contains("Server error 500.") == true)
        #expect(labelled.cleanupError?.contains("Server error 403.") == true)
        expectNoEcho([try savedText(store, entry.id)] + shownTexts(for: labelled))

        var summarized = labelled
        summarized.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "m", summaryModelID: "m",
            summaryProviderID: TransformProviderKind.groq.rawValue)
        try await store.persist(summarized)
        let runner = MeetingSummaryRunner(
            isInstalled: { _ in true }, waitUntilInstalled: { _ in },
            generate: { _, _, _ in throw HTTPError.server(503, echo) }, names: { [:] })
        #expect(await runner.run(entry: summarized, store: store) == .published)
        expectNoEcho([try String(contentsOf: store.summaryURL(for: entry.id), encoding: .utf8)])
        let hash = runner.source(for: summarized).hash
        func display(_ load: MeetingSummaryLoad?) -> MeetingSummaryDisplay? {
            MeetingSummaryDisplay.resolve(
                entry: summarized, load: load, currentSourceHash: hash, isRunning: false, saveFailure: nil)
        }
        #expect(
            display(store.summaries[entry.id])
                == .failed(message: "Server error 503. The provider is having trouble. Try again in a moment."))
        let old = MeetingSummaryRecord(modelID: "m", sourceHash: hash, phase: .failed(message: echo))
        #expect(display(.record(old))?.allowsRetry == true)
        expectNoEcho([display(.record(old)).map { "\($0)" }])
    }

    @Test("only a capture failure says the recording is incomplete", arguments: [true, false])
    func truncatedLaneNamesItsCause(lostCapture: Bool) async throws {
        let store = MeetingStore(rootURL: root())
        let entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        let cause =
            lostCapture
            ? failure(.audioInput, "meeting-system-capture-ended") : failure(.stt, "meeting-stt-finalization-deadline")
        try await store.finish(
            entry,
            result: MeetingResult(
                state: .partial, durationSeconds: 60, segments: [try segment()], sourceFailures: [.system: cause],
                laneOutcomes: [.system: .truncated, .microphone: .captured]))
        var saved = try #require(store.entries.first)
        for complete in [false, true] {
            saved.primaryTranscriptionComplete = complete
            let text = try #require(MeetingUIProjection.notices(for: saved).first?.text)
            #expect(text.contains("Mac audio ended early") == lostCapture, "\(text)")
        }
        saved.segments = []
        let shown = try #require(MeetingUIProjection.failure(for: saved))
        #expect(shown.message.contains("Mac audio ended early") == lostCapture)
        #expect(shown.explainsCause == lostCapture)
    }

    @Test("a live transcription failure is not shown as a disconnected source")
    func liveTranscriptionFailureIsNotDisconnection() {
        func snapshot(_ module: ModuleKind, _ state: MeetingCoordinatorState = .recording) -> MeetingLiveSnapshot {
            MeetingLiveSnapshot(
                state: state, isReplaying: false, startsAfterStop: false, modelLabel: "Model", startedAt: Date(),
                fixedElapsedSeconds: nil, microphoneLabel: "Mic",
                sourceStates: [.microphone: .failed(failure(module, "any")), .system: .failed(failure(module, "any"))])
        }
        #expect(snapshot(.audioInput).disconnection?.contains("Nothing is being recorded") == true)
        #expect(snapshot(.stt).disconnection == nil)
        #expect(MeetingUIProjection.sourceStatus(.failed(failure(.stt, "any"))) != "Disconnected")
    }

    private func root() -> URL {
        TestDataRoot.activate()
        return TestDataRoot.url.appending(path: "meeting-diagnostics-\(UUID().uuidString)")
    }

    private func savedText(_ store: MeetingStore, _ id: UUID) throws -> String {
        try String(contentsOf: store.directory(for: id).appending(path: "meeting.json"), encoding: .utf8)
    }

    private func segment() throws -> MeetingTranscriptSegment {
        try #require(MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "kept words"))
    }
}

private func failure(_ module: ModuleKind, _ code: String) -> EngineFailure {
    EngineFailure(module: module, kind: .recoverable, code: code, message: echo, underlying: echo)
}
