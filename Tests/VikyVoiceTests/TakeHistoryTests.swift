import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Take history", .serialized, IsolatedSettings())
@MainActor
struct TakeHistoryTests {
    private static let partialResult = STTResult(
        text: "one [untranscribed 10:00–20:00]", state: .final,
        segments: [
            STTSegment(index: 0, start: 0, end: 600, text: "one"),
            STTSegment(
                index: 1, start: 600, end: 1_200,
                failure: EngineFailure(
                    module: .stt, kind: .recoverable, code: "http-503", message: "Service unavailable")),
        ])

    @Test("words survive in history when the take's audio could not be written")
    func failedAudioWriteKeepsWords() async throws {
        let harness = await Harness(audio: .writeFails)
        defer { harness.cleanUp() }
        let session = await harness.beginTake()
        session.complete(STTResult(text: "hello", state: .final))
        await harness.settle()

        let entry = try #require(harness.store.recordings.first)
        #expect(entry.transcript == "hello")
        #expect(entry.errorMessage?.hasPrefix("Recording audio history failed") == true)
        #expect(try harness.savedRows().map(\.transcript) == ["hello"])
        let writeFailure = ErrorPresenter.present(CocoaError(.fileWriteOutOfSpace), phase: .transcription)
        #expect(WidgetCardCenter.shared.errorCard?.raw == writeFailure.raw)
    }

    @Test("words survive in history when the take's audio could not be moved")
    func failedRelocationKeepsWords() async throws {
        let harness = await Harness(audio: .vanishes)
        defer { harness.cleanUp() }
        let session = await harness.beginTake()
        session.complete(STTResult(text: "hello", state: .final))
        await harness.settle()

        let entry = try #require(harness.store.recordings.first)
        #expect(entry.transcript == "hello")
        #expect(entry.errorMessage?.hasPrefix("Recording audio history failed") == true)
    }

    @Test("a take with neither words nor audio leaves no history row")
    func emptyTakeWithoutAudioLeavesNoRow() async {
        let harness = await Harness(audio: .writeFails)
        defer { harness.cleanUp() }
        let session = await harness.beginTake()
        session.fail()
        await harness.settle()

        #expect(harness.store.recordings.isEmpty)
    }

    @Test("pausing keeps the note that the audio was not saved")
    func pausedTakeKeepsAudioNote() async throws {
        let harness = await Harness(audio: .writeFails)
        defer { harness.cleanUp() }
        let session = await harness.beginTake()
        harness.appState.togglePause()
        session.complete(STTResult(text: "hello", state: .final))
        await harness.settle()

        let note = try #require(harness.store.recordings.first?.errorMessage)
        #expect(note.contains("Recording audio history failed"))
        #expect(note.hasSuffix("Paused — not delivered"))
    }

    @Test("pausing behind an earlier take keeps the note naming the failed part")
    func queuedPausedTakeKeepsPartialNote() async throws {
        let harness = await Harness(audio: .saved)
        defer { harness.cleanUp() }
        let first = await harness.beginTake()
        let second = await harness.beginTake()
        second.complete(Self.partialResult)
        for _ in 0..<200 { await Task.yield() }
        harness.appState.togglePause()
        first.complete(STTResult(text: "first", state: .final))
        await harness.settle()

        let row = try #require(harness.store.recordings.first { $0.parts != nil })
        let note = try #require(row.errorMessage)
        #expect(note.hasPrefix("Part 2 of 2"))
        #expect(note.hasSuffix("Paused — not delivered"))
    }

    @Test("a paused take that cannot be saved is not described as delivered", arguments: [true, false])
    func saveFailureNamesWhetherTheTakeWasDelivered(paused: Bool) async throws {
        let harness = await Harness(audio: .saved)
        defer { harness.cleanUp() }
        harness.store.recordingsFileOverride = harness.fixture.directory
        let session = await harness.beginTake()
        if paused { harness.appState.togglePause() }
        session.complete(STTResult(text: "hello", state: .final))
        await harness.settle()

        let note = try #require(harness.store.recordings.first?.errorMessage)
        #expect(note.lowercased().contains("couldn't save to history"))
        #expect(note.contains("Delivered, but") == (paused == false))
        #expect(note.contains("Paused — not delivered") == paused)
    }

    @Test("two overlapping retranscriptions of one recording transcribe it once")
    func overlappingRetranscriptionsRunOnce() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        var enginesMade = 0
        let appState = AppState(
            makeSTTEngine: { _ in
                enginesMade += 1
                return FinalTextEngine(text: "again")
            }, store: fixture.store)
        await fixture.store.whenLoaded()
        let entry = RecordingEntry(
            id: UUID(), date: Date(), duration: 1, transcript: "", transformedText: nil,
            provider: "Custom", model: "test-model", errorMessage: "Transcription failed",
            fileName: "\(UUID().uuidString).m4a")
        try FileManager.default.createDirectory(
            at: entry.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await TakeAudioFile.write([Float](repeating: 0.25, count: 16_000), to: entry.fileURL)
        defer { try? FileManager.default.removeItem(at: entry.fileURL) }
        fixture.store.addRecording(entry)

        async let first: Void = appState.retranscribe(entry.id)
        async let second: Void = appState.retranscribe(entry.id)
        _ = await (first, second)

        #expect(enginesMade == 1)
        #expect(fixture.store.recordings.first?.transcript == "again")
        await appState.retranscribe(entry.id)
        #expect(enginesMade == 2)
    }
}

@MainActor
private final class Harness {
    enum Audio { case saved, writeFails, vanishes }

    let fixture = IsolatedStore()
    let settings = SettingsScratch()
    let appState: AppState
    private let sessions = SessionQueue()
    var store: Store { fixture.store }

    init(audio: Audio) async {
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        let sessions = sessions
        appState = AppState(
            makeDictationSession: { _ in sessions.make() },
            writeTakeAudio: { _, url in
                switch audio {
                case .saved:
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data([0x07]).write(to: url)
                case .writeFails: throw CocoaError(.fileWriteOutOfSpace)
                case .vanishes: break
                }
            },
            playSystemSound: { _ in }, store: fixture.store)
        await fixture.store.whenLoaded()
    }

    func beginTake() async -> HistoryDictationSession {
        appState.startRecording()
        for _ in 0..<50 { await Task.yield() }
        appState.beginDeliveryForTesting()
        for _ in 0..<50 { await Task.yield() }
        return sessions.latest
    }

    func settle() async {
        let limit = ContinuousClock.now.advanced(by: .seconds(5))
        while appState.status != .idle, ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(appState.status == .idle)
    }

    func savedRows() throws -> [RecordingEntry] {
        let file = fixture.directory.appending(path: "recordings.json")
        return try JSONDecoder().decode([RecordingEntry].self, from: Data(contentsOf: file))
    }

    func cleanUp() {
        settings.restore()
        fixture.removeFiles()
    }
}

@MainActor
private final class SessionQueue {
    private(set) var latest = HistoryDictationSession()

    func make() -> HistoryDictationSession {
        latest = HistoryDictationSession()
        return latest
    }
}

private struct FinalTextEngine: STTEngine {
    let text: String
    let id = ModuleID(rawValue: "final-text-stt")
    let capabilities = STTCapabilities(streaming: false, wantsSampleRate: 16_000)

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}
    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(STTResult(text: text, state: .final))
            continuation.finish()
        }
    }
}

@MainActor
private final class HistoryDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    let resolvedInputDeviceUID: String? = nil
    private let continuation: AsyncStream<EngineEvent>.Continuation

    init() { (events, continuation) = AsyncStream<EngineEvent>.makeStream() }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn: continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn: continuation.yield(.sessionState(.transcribing))
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default: break
        }
    }

    func complete(_ result: STTResult) {
        continuation.yield(.turnCompleted(turn: 1, transcript: result, timing: TurnTiming()))
    }

    func fail() {
        continuation.yield(
            .turnFailed(
                turn: 1,
                failure: EngineFailure(
                    module: .stt, kind: .recoverable, code: "http-503", message: "Service unavailable"),
                timing: TurnTiming()))
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { [Float](repeating: 0.25, count: 16_000) }
    func shutdown() async { continuation.finish() }
}
