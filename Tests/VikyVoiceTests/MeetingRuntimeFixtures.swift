import Foundation
import Synchronization
import Testing
import VikyEngineAppleAudio
import VikyEngineAppleMeeting
import VikyEngineCore

@testable import VikyVoice

enum MeetingRuntime: CaseIterable, Sendable {
    case swift, rust

    var transcripts: MeetingTranscriptProjection {
        switch self {
        case .swift: .swift
        case .rust: .rust
        }
    }

    var defaultAssembly: MeetingAssembly {
        switch self {
        case .swift: .production
        case .rust: .rust()
        }
    }

    var makeProviderSTT: @Sendable (MeetingProviderSnapshot) throws -> any STTEngine {
        switch self {
        case .swift: { try MeetingEngineFactory.speechEngine(for: $0) }
        case .rust: { try MeetingEngineFactory.rustSpeechEngine(for: $0) }
        }
    }

    func assembly(
        system: ScriptedMeetingSystem, microphone: ScriptedMeetingMicrophone,
        makeSTT: @escaping @Sendable (MeetingProviderSnapshot) throws -> any STTEngine,
        makeDecoder: @escaping MeetingAssembly.MakeDecoder = { _ in { AmplitudeSTT(streaming: false) } }
    ) -> MeetingAssembly {
        switch self {
        case .rust:
            return .rust(
                makeSystem: { system }, makeMicrophone: { microphone }, makeSTT: makeSTT, makeDecoder: makeDecoder)
        case .swift:
            let dependencies = MeetingEngineFactory.Dependencies(
                makeSystem: { system }, makeMicrophone: { microphone }, makeSTT: makeSTT,
                makeSession: { modules, deadline in
                    EngineMeetingSessionAdapter(MeetingSession(modules: modules, finalizationDeadline: deadline))
                })
            return .swift(dependencies: dependencies, makeDecoder: makeDecoder)
        }
    }
}

extension MeetingStore {
    func addCrashedMeeting(rootURL: URL) async throws -> MeetingEntry {
        let crashed = try await MeetingStore(rootURL: rootURL).begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        try writeMeetingPlaybackCAF(
            to: archiveURL(for: crashed.id, source: .system), amplitude: AmplitudeSTT.systemAmplitude)
        try writeMeetingPlaybackCAF(
            to: archiveURL(for: crashed.id, source: .microphone), amplitude: AmplitudeSTT.microphoneAmplitude)
        await load()
        return try #require(entries.first)
    }
}

private struct ScriptedPackets {
    private var end = 0.0

    mutating func next(amplitude: Float) -> MeetingCapturePacket {
        let start = max(ProcessInfo.processInfo.systemUptime, end)
        end = start + 1
        return MeetingCapturePacket(
            chunk: AudioChunk(samples: Array(repeating: amplitude, count: 16_000), startSample: 0),
            captureStartSeconds: start, captureEndSeconds: end)
    }
}

actor ScriptedMeetingSystem: SystemAudioInput {
    private(set) var starts = 0
    private(set) var stops = 0
    private var packets = ScriptedPackets()
    private var continuation: AsyncThrowingStream<SystemAudioEvent, Error>.Continuation?

    func start() async throws -> AsyncThrowingStream<SystemAudioEvent, Error> {
        starts += 1
        let pair = AsyncThrowingStream<SystemAudioEvent, Error>.makeStream()
        continuation = pair.continuation
        return pair.stream
    }

    func push() { continuation?.yield(.packet(packets.next(amplitude: AmplitudeSTT.systemAmplitude))) }
    func push(_ packet: MeetingCapturePacket) { continuation?.yield(.packet(packet)) }
    func end() { continuation?.finish() }

    func stop() async {
        stops += 1
        continuation?.finish()
    }
}

actor ScriptedMeetingMicrophone: MeetingMicrophoneInput {
    private(set) var requestedDevices: [AudioDeviceSelection] = []
    private(set) var stops = 0
    private(set) var isOpen = false
    private var holdsStart = false
    private var packets = ScriptedPackets()
    private var continuation: AsyncThrowingStream<MeetingCapturePacket, Error>.Continuation?

    func holdStart() { holdsStart = true }
    func releaseStart() { holdsStart = false }

    func startMeetingCapture(device: AudioDeviceSelection) async throws -> AsyncThrowingStream<
        MeetingCapturePacket, Error
    > {
        requestedDevices.append(device)
        while holdsStart { try? await Task.sleep(for: .milliseconds(2)) }
        let pair = AsyncThrowingStream<MeetingCapturePacket, Error>.makeStream()
        continuation = pair.continuation
        isOpen = true
        return pair.stream
    }

    func push() { continuation?.yield(packets.next(amplitude: AmplitudeSTT.microphoneAmplitude)) }
    func push(_ packet: MeetingCapturePacket) { continuation?.yield(packet) }
    func end(throwing failure: EngineFailure? = nil) { continuation?.finish(throwing: failure) }

    func stopMeetingCapture() async {
        stops += 1
        isOpen = false
        continuation?.finish()
    }
}

final class AmplitudeSTT: STTEngine {
    static let systemAmplitude: Float = 0.25
    static let microphoneAmplitude: Float = 0.5

    static let moduleID = ModuleID(rawValue: "amplitude-test")

    let id = AmplitudeSTT.moduleID
    let capabilities: STTCapabilities
    private let state = Mutex((held: false, waiting: 0))

    init(streaming: Bool = true) {
        capabilities = STTCapabilities(streaming: streaming, wantsSampleRate: 16_000)
    }

    var waiting: Int { state.withLock { $0.waiting } }
    func hold() { state.withLock { $0.held = true } }
    func release() { state.withLock { $0.held = false } }

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let peak = await Self.peak(of: audio)
                state.withLock { $0.waiting += 1 }
                while state.withLock({ $0.held }), !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                state.withLock { $0.waiting -= 1 }
                guard !Task.isCancelled else { return continuation.finish(throwing: CancellationError()) }
                continuation.yield(STTResult(text: Self.text(forPeak: peak), state: .final))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func peak(of audio: STTAudioSource) async -> Float {
        switch audio {
        case .samples(let samples, _): return samples.max() ?? 0
        case .stream(let chunks, _):
            var peak: Float = 0
            for await samples in chunks { peak = max(peak, samples.max() ?? 0) }
            return peak
        }
    }

    private static func text(forPeak peak: Float) -> String {
        switch peak {
        case microphoneAmplitude: "spoken here"
        case systemAmplitude: "heard remotely"
        default: ""
        }
    }
}
