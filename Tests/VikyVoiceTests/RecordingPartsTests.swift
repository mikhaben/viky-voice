import Foundation
import Synchronization
import Testing
import VikyEngineAppleSTT
import VikyEngineCore

@testable import VikyVoice

private let unavailable = EngineFailure(
    module: .stt, kind: .recoverable, code: "http-503", message: "Service unavailable")

/// A long take's parts live on its history entry so the recordings list can show them. History
/// written before parts existed must keep loading, and the entry's note must name the part that
/// failed.
struct RecordingPartsTests {
    private func part(_ index: Int, failed: Bool = false, silent: Bool = false, text: String = "")
        -> RecordingPart
    {
        RecordingPart(
            index: index, start: Double(index) * 600, end: Double(index + 1) * 600, text: text,
            failureReason: failed ? "Service unavailable (HTTP 503)" : nil, silent: silent)
    }

    @Test("an entry with a failed part round-trips through JSON")
    func partsRoundTrip() throws {
        let entry = RecordingEntry(
            id: UUID(), date: Date(timeIntervalSince1970: 1_000), duration: 1_800,
            transcript: "one [untranscribed 10:00–20:00] three", transformedText: nil, provider: "Groq",
            model: "whisper", errorMessage: nil, fileName: "a.m4a",
            parts: [part(0, text: "one"), part(1, failed: true), part(2, text: "three")])
        let decoded = try JSONDecoder().decode(RecordingEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
    }

    @Test("history written before parts existed decodes with no parts")
    func oldEntryDecodes() throws {
        let json = """
            {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":0,"duration":12,"transcript":"hi",
            "provider":"Groq","model":"whisper","fileName":"a.m4a"}
            """
        let decoded = try JSONDecoder().decode(RecordingEntry.self, from: Data(json.utf8))
        #expect(decoded.transcript == "hi")
        #expect(decoded.parts == nil)
    }

    @Test("segments map to parts in take order with filtered text, failure reason, and silence")
    func mappingKeepsOrderAndReasons() throws {
        let segments = [
            STTSegment(index: 2, start: 1_200, end: 1_500, skippedSilent: true),
            STTSegment(index: 0, start: 0, end: 600, text: "[music] one um"),
            STTSegment(index: 1, start: 600, end: 1_200, failure: unavailable),
        ]
        let parts = try #require(RecordingPart.parts(from: segments, removeFillerWords: true))
        #expect(parts.map(\.index) == [0, 1, 2])
        #expect(parts[0].text == "one")
        #expect(parts[0].failureReason == nil)
        #expect(parts[1].text == "")
        #expect(parts[1].failureReason?.contains("Service unavailable") == true)
        #expect(parts[2].silent)
        #expect(parts[2].failureReason == nil)
        #expect(RecordingPart.parts(from: nil, removeFillerWords: false) == nil)
    }

    @Test("the note names the first failed part and counts the others")
    func failureMessageNamesThePart() {
        let parts = [part(0), part(1, failed: true), part(2), part(3, failed: true), part(4)]
        #expect(
            RecordingPart.failureMessage(for: parts)
                == "Part 2 of 5 (10:00–20:00) wasn't transcribed — Service unavailable (HTTP 503). Retranscribe to try again. (+1 more)"
        )
        #expect(RecordingPart.failureMessage(for: [part(0), part(1, silent: true)]) == nil)
        #expect(RecordingPart.failureMessage(for: nil) == nil)
    }

    @Test("a part's time range reads exactly as the engine's gap marker writes it")
    func timeRangeMatchesGapMarker() {
        for (start, end) in [(602.0, 1_205.0), (3_600.0, 4_205.0), (0.0, 59.9)] {
            let part = RecordingPart(
                index: 0, start: start, end: end, text: "", failureReason: nil, silent: false)
            #expect(STTSegmentation.gapMarker(start: start, end: end) == "[untranscribed \(part.timeRange)]")
        }
    }
}

/// A part that failed leaves a gap marker in the transcript. The marker has to survive every step to
/// the delivered text and history — the output filter, a transformation — or a gap disappears
/// silently, and a take whose only text is a marker would be discarded with its audio as "no speech".
@Suite("Recording parts through the pipeline", .serialized, IsolatedSettings())
@MainActor
struct RecordingPartsPipelineTests {
    private static let markedText = "one [untranscribed 10:00–20:00] three"
    private static let threeParts = [
        STTSegment(index: 0, start: 0, end: 600, text: "one"),
        STTSegment(index: 1, start: 600, end: 1_200, failure: unavailable),
        STTSegment(index: 2, start: 1_200, end: 1_800, text: "three"),
    ]

    private struct Harness {
        let appState: AppState
        let session: PartsDictationSession
        let fixture: IsolatedStore
        let settings: SettingsScratch
        /// Where the pipeline wrote the take's audio. Asserted instead of `entry.fileURL`, which
        /// re-reads `SettingsKeys.recordingsPath` — a setting sibling suites change.
        let writtenURL: WrittenURL

        var audioKept: Bool {
            writtenURL.value.withLock { $0 }.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    private func makeHarness(
        transform: (@Sendable (String) async throws -> String)? = nil
    ) async -> Harness {
        let fixture = IsolatedStore()
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        let session = PartsDictationSession()
        let writtenURL = WrittenURL()
        let appState = AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                writtenURL.value.withLock { $0 = url }
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x07]).write(to: url)
            },
            runTransformation: { _, _, _, transcript in try await transform?(transcript) ?? transcript },
            playSystemSound: { _ in }, store: fixture.store)
        await appState.store.whenLoaded()
        if transform != nil {
            let preset = TransformationPreset(
                id: UUID(), name: "test", provider: .groq, model: "test", systemPrompt: "test")
            appState.store.addTransformation(preset)
            settings.capture("activeTransformationID")
            appState.store.activeTransformationID = preset.id
        }
        return Harness(
            appState: appState, session: session, fixture: fixture, settings: settings, writtenURL: writtenURL)
    }

    /// Records a take that completes with `result` and returns the entry it persisted, if any.
    private func runTake(_ harness: Harness, result: STTResult) async -> RecordingEntry? {
        let before = harness.appState.store.recordings.count
        harness.appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        harness.appState.beginDeliveryForTesting()
        for _ in 0..<20 { await Task.yield() }
        harness.session.emitCompleted(result)
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(3))
        while harness.appState.store.recordings.count == before, clock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return harness.appState.store.recordings.count > before ? harness.appState.store.recordings.first : nil
    }

    private func cleanUp(_ harness: Harness) async {
        await harness.appState.cancelDictation()
        if let id = WidgetCardCenter.shared.errorCard?.id {
            WidgetCardCenter.shared.dismissError(id)
        }
        harness.settings.restore()
        harness.fixture.removeFiles()
    }

    @Test("a take with a failed middle part keeps its marker, its parts, the named error, and its audio")
    func failedPartIsKept() async throws {
        let harness = await makeHarness()
        let entry = try #require(
            await runTake(
                harness, result: STTResult(text: Self.markedText, state: .final, segments: Self.threeParts)))
        #expect(entry.transcript == Self.markedText)
        #expect(entry.parts?.count == 3)
        #expect(entry.parts?[1].failureReason != nil)
        #expect(entry.errorMessage?.hasPrefix("Part 2 of 3 (10:00–20:00) wasn't transcribed — ") == true)
        #expect(harness.audioKept)
        await cleanUp(harness)
    }

    @Test("a take whose only text is a gap marker is kept with its audio, not discarded as no speech")
    func gapOnlyTakeIsKept() async throws {
        let harness = await makeHarness()
        let segments = [
            STTSegment(index: 0, start: 0, end: 600, failure: unavailable),
            STTSegment(index: 1, start: 600, end: 700, skippedSilent: true),
        ]
        let entry = try #require(
            await runTake(
                harness,
                result: STTResult(text: "[untranscribed 0:00–10:00]", state: .final, segments: segments)))
        #expect(entry.transcript == "[untranscribed 0:00–10:00]")
        #expect(entry.parts?.map(\.silent) == [false, true])
        #expect(harness.audioKept)
        await cleanUp(harness)
    }

    @Test("a transformation that drops a gap marker falls back to the marked transcript")
    func droppedMarkerFallsBack() async throws {
        let harness = await makeHarness(transform: { _ in "ONE THREE" })
        let entry = try #require(
            await runTake(
                harness, result: STTResult(text: Self.markedText, state: .final, segments: Self.threeParts)))
        #expect(entry.transformedText == nil)
        #expect(entry.transcript == Self.markedText)
        #expect(entry.errorMessage?.contains("dropped the untranscribed-part markers") == true)
        #expect(entry.errorMessage?.hasPrefix("Part 2 of 3") == true)
        await cleanUp(harness)
    }

    @Test("a transformation that keeps every gap marker is delivered")
    func keptMarkerIsDelivered() async throws {
        let harness = await makeHarness(transform: { _ in "ONE [untranscribed 10:00–20:00] THREE" })
        let entry = try #require(
            await runTake(
                harness, result: STTResult(text: Self.markedText, state: .final, segments: Self.threeParts)))
        #expect(entry.transformedText == "ONE [untranscribed 10:00–20:00] THREE")
        #expect(entry.errorMessage?.contains("dropped") == false)
        #expect(WidgetCardCenter.shared.errorCard?.title == "Incomplete transcript")
        await cleanUp(harness)
    }

    @Test("retranscribing replaces the parts: set by a multi-part result, cleared by a one-part one")
    func retranscribeReplacesParts() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()

        let results = ResultQueue([
            STTResult(text: Self.markedText, state: .final, segments: Self.threeParts),
            STTResult(text: "all of it", state: .final),
        ])
        let appState = AppState(
            makeSTTEngine: { _ in StubSTTEngine(result: results.next()) }, store: fixture.store)
        await appState.store.whenLoaded()

        let fileName = "\(UUID().uuidString).m4a"
        let url = Store.recordingsDirectory.appending(path: fileName)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await TakeAudioFile.write([Float](repeating: 0.25, count: 16_000), to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let entry = RecordingEntry(
            id: UUID(), date: Date(), duration: 1, transcript: "", transformedText: nil,
            provider: "Custom", model: "test-model", errorMessage: "Transcription failed", fileName: fileName)
        appState.store.addRecording(entry)

        await appState.retranscribe(entry.id)
        let first = try #require(appState.store.recordings.first { $0.id == entry.id })
        #expect(first.transcript == Self.markedText)
        #expect(first.parts?.count == 3)
        #expect(first.errorMessage?.hasPrefix("Part 2 of 3") == true)

        await appState.retranscribe(entry.id)
        let second = try #require(appState.store.recordings.first { $0.id == entry.id })
        #expect(second.transcript == "all of it")
        #expect(second.parts == nil)
        #expect(second.errorMessage == nil)
    }

    @Test(
        "overlapping transformation errors keep the newest failing take's ownership until a later clean take delivers"
    )
    func olderFailingTakeDoesNotStealNewerFailureOwnership() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        defer {
            if let id = WidgetCardCenter.shared.errorCard?.id {
                WidgetCardCenter.shared.dismissError(id)
            }
        }

        let sessions = SessionQueue()
        let gates = TransformGateBox()
        let appState = AppState(
            makeDictationSession: { _ in sessions.make() },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x07]).write(to: url)
            },
            runTransformation: { _, _, _, transcript in
                try await gates.handle(transcript)
            },
            playSystemSound: { _ in },
            store: fixture.store)
        await appState.store.whenLoaded()
        let preset = TransformationPreset(
            id: UUID(), name: "test", provider: .groq, model: "test", systemPrompt: "test")
        appState.store.addTransformation(preset)
        settings.capture("activeTransformationID")
        appState.store.activeTransformationID = preset.id

        func startAndStopTake(text: String) async throws -> PartsDictationSession {
            let indexBefore = sessions.count
            appState.startRecording()
            let started = await waitForObserved(within: .seconds(2)) {
                sessions.count > indexBefore && appState.captureState == .recording
            }
            #expect(started)
            let session = try #require(sessions.last)
            appState.beginDeliveryForTesting()
            let stopped = await waitForObserved(within: .seconds(2)) { appState.captureState == .idle }
            #expect(stopped)
            session.emitCompleted(STTResult(text: text, state: .final))
            return session
        }

        _ = try await startAndStopTake(text: "take-A")
        await gates.waitUntilEntered("take-A")
        _ = try await startAndStopTake(text: "take-B")
        await gates.waitUntilEntered("take-B")

        let sameError = LLMError.missingAPIKey(provider: "Groq")
        gates.resume("take-B", with: .failure(sameError))
        let cardPostedForB = await waitForObserved(within: .seconds(2)) {
            WidgetCardCenter.shared.errorCard?.title == "Groq needs an API key"
        }
        #expect(cardPostedForB)

        gates.resume("take-A", with: .failure(sameError))
        let bothDelivered = await waitForObserved(within: .seconds(3)) {
            appState.store.recordings.count == 2
        }
        #expect(bothDelivered)
        #expect(WidgetCardCenter.shared.errorCard?.title == "Groq needs an API key")

        _ = try await startAndStopTake(text: "take-C")
        await gates.waitUntilEntered("take-C")
        gates.resume("take-C", with: .success("CLEAN C"))
        let thirdDelivered = await waitForObserved(within: .seconds(3)) {
            appState.store.recordings.count == 3
        }
        #expect(thirdDelivered)
        #expect(WidgetCardCenter.shared.errorCard == nil)
        await appState.cancelDictation()
    }
}

@MainActor
private final class SessionQueue {
    private var created: [PartsDictationSession] = []
    var count: Int { created.count }
    var last: PartsDictationSession? { created.last }

    func make() -> PartsDictationSession {
        let session = PartsDictationSession()
        created.append(session)
        return session
    }
}

private final class TransformGateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [String: CheckedContinuation<String, Error>] = [:]
    private var pending: [String: Result<String, Error>] = [:]
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]

    func handle(_ key: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<String, Error>?
            let waiter: CheckedContinuation<Void, Never>?
            lock.lock()
            ready = pending.removeValue(forKey: key)
            if ready == nil { continuations[key] = continuation }
            waiter = waiters.removeValue(forKey: key)
            lock.unlock()
            waiter?.resume()
            if let ready { continuation.resume(with: ready) }
        }
    }

    func waitUntilEntered(_ key: String) async {
        await withCheckedContinuation { continuation in
            let alreadyEntered: Bool
            lock.lock()
            alreadyEntered = continuations[key] != nil
            if !alreadyEntered { waiters[key] = continuation }
            lock.unlock()
            if alreadyEntered { continuation.resume() }
        }
    }

    func resume(_ key: String, with result: Result<String, Error>) {
        lock.lock()
        let continuation = continuations.removeValue(forKey: key)
        if continuation == nil { pending[key] = result }
        lock.unlock()
        continuation?.resume(with: result)
    }
}

private final class WrittenURL: Sendable {
    let value = Mutex<URL?>(nil)
}

/// Hands out one result per call, in order.
private final class ResultQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [STTResult]

    init(_ results: [STTResult]) { self.results = results }

    func next() -> STTResult {
        lock.withLock { results.removeFirst() }
    }
}

private struct StubSTTEngine: STTEngine {
    let result: STTResult
    let id = ModuleID(rawValue: "stub-stt")
    let capabilities = STTCapabilities(streaming: false, wantsSampleRate: 16_000)

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}
    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(result)
            continuation.finish()
        }
    }
}

/// Accepts a turn, answers a stop with the transcribing state, and completes when the test says so
/// with whatever result the test hands it; retained audio is one second of speech-level signal.
@MainActor
private final class PartsDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn:
            continuation.yield(.sessionState(.transcribing))
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default:
            break
        }
    }

    func emitCompleted(_ result: STTResult) {
        continuation.yield(.turnCompleted(turn: 1, transcript: result, timing: TurnTiming()))
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { [Float](repeating: 0.25, count: 16_000) }

    func shutdown() async { continuation.finish() }
}
