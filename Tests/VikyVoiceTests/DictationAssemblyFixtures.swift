import Foundation
import Synchronization
import VikyEngineCore

@testable import VikyVoice

final class AssemblyProbe: Sendable {
    private let builds = Mutex(0)

    var sttBuilds: Int { builds.withLock { $0 } }

    func recordSTTBuild() {
        builds.withLock { $0 += 1 }
    }

    func counting(_ makeSTT: @escaping DictationAssembly.MakeSTT) -> DictationAssembly.MakeSTT {
        { config in
            self.recordSTTBuild()
            return try makeSTT(config)
        }
    }
}

func scriptedAssembly(
    input: any AudioInput,
    probe: AssemblyProbe = AssemblyProbe(),
    makeSTT: @escaping @Sendable (DictationConfig) throws -> any STTEngine = { _ in NullSTT() }
) -> DictationAssembly {
    DictationAssembly(
        input: input, startFiltered: nil, makeSTT: probe.counting(makeSTT))
}

final class RefusingAudioInput: AudioInput {
    let failure: EngineFailure

    init(failure: EngineFailure) {
        self.failure = failure
    }

    func devices() async throws(EngineFailure) -> [AudioDevice] { [] }
    func setPreferredDevice(_ selection: AudioDeviceSelection) async {}
    func start() async throws(EngineFailure) -> AsyncStream<AudioChunk> { throw failure }
    func stop() async {}
    func push(_ samples: [Float]) async -> Bool { false }
}

struct ScriptedTranscription: Sendable {
    var preview: String?
    var finalText = ""
    var segments: [STTSegment]?
    var failure: EngineFailure?
    var hold: SettlementLatch?
}

final class GatedStreamingSTT: STTEngine {
    let id = ModuleID(rawValue: "gated-streaming-stt")
    let capabilities = STTCapabilities(streaming: true, languages: nil, wantsSampleRate: 16_000)
    private let scripts: Mutex<[ScriptedTranscription]>

    init(_ scripts: [ScriptedTranscription]) {
        self.scripts = Mutex(scripts)
    }

    func isAvailable() async -> Bool { true }

    func prepare() async throws(EngineFailure) {}

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        let script = scripts.withLock { $0.isEmpty ? ScriptedTranscription() : $0.removeFirst() }
        return AsyncThrowingStream { continuation in
            let work = Task {
                if let preview = script.preview {
                    continuation.yield(STTResult(text: preview, state: .preview))
                }
                if case .stream(let samples, _) = audio {
                    for await _ in samples {}
                }
                await script.hold?.wait()
                if let failure = script.failure {
                    continuation.finish(throwing: failure)
                    return
                }
                continuation.yield(STTResult(text: script.finalText, state: .final, segments: script.segments))
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
}

@MainActor
func pollUntil(within deadline: Duration = .seconds(5), _ condition: @MainActor () async -> Bool) async -> Bool {
    let limit = ContinuousClock.now.advanced(by: deadline)
    while await !condition() {
        guard ContinuousClock.now < limit else { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}
