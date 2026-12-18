import CoreAudio
import Synchronization
import Testing
import VikyEngineAppleAudio
import VikyEngineCore
import VikyRust

@testable import VikyVoice

enum DictationRuntime: CaseIterable, Sendable {
    case swift, rust

    var makeProviderSTT: DictationAssembly.MakeSTT {
        switch self {
        case .swift: { try STTEngineFactory.make($0) }
        case .rust: { try STTEngineFactory.makeRust($0) }
        }
    }
}

final class ScriptedMicrophone: AudioInput {
    private struct Capture: Sendable {
        let deliver: @Sendable (_ samples: [Float], _ startSample: Int64, _ capturedAt: UInt64) -> Void
        let finish: @Sendable (EngineFailure?) -> Void
    }

    private struct State {
        var capture: Capture?
        var openGate: SettlementLatch?
        var closeGate: SettlementLatch?
        var openings = 0
        var nextSample: Int64 = 0
        var reportDeviceEvent: (@Sendable (AudioDeviceEvent) -> Bool)?
    }

    static let queueCapacitySamples = 480_000

    let uid = "scripted-microphone"
    private let state = Mutex(State())
    private let clock: @Sendable () -> UInt64

    init(clock: @escaping @Sendable () -> UInt64 = { AppleAudioInput.captureClockNanoseconds }) {
        self.clock = clock
    }

    var isOpen: Bool { state.withLock { $0.capture != nil } }
    var openings: Int { state.withLock { $0.openings } }

    @MainActor
    func assembly(
        _ runtime: DictationRuntime, probe: AssemblyProbe = AssemblyProbe(),
        makeSTT: @escaping DictationAssembly.MakeSTT = { _ in NullSTT() }
    ) throws -> DictationAssembly {
        switch runtime {
        case .swift:
            DictationAssembly(
                input: self,
                startFiltered: { filter async throws(EngineFailure) in await self.start(filter: filter) },
                makeSTT: probe.counting(makeSTT),
                makePauseGate: { [clock] in
                    CapturePauseGate(hostTime: { AudioConvertNanosToHostTime(clock()) })
                })
        case .rust:
            try rustAssembly(sessionBudget: SessionBudget(), makeSTT: probe.counting(makeSTT))
        }
    }

    @MainActor
    func rustAssembly(
        inputBudget: AudioSampleBudget? = nil, sessionBudget: SessionBudget,
        lifecycle: ModelLifecycle = .production,
        makeSTT: DictationAssembly.MakeSTT? = { _ in NullSTT() }
    ) throws -> DictationAssembly {
        try rustRuntime(
            inputBudget: inputBudget, sessionBudget: sessionBudget, lifecycle: lifecycle, makeSTT: makeSTT
        ).assembly
    }

    @MainActor
    func rustRuntime(
        inputBudget: AudioSampleBudget? = nil, sessionBudget: SessionBudget = SessionBudget(),
        lifecycle: ModelLifecycle = .production,
        makeSTT: DictationAssembly.MakeSTT? = { _ in NullSTT() }
    ) throws -> RustDictationRuntime {
        RustDictationRuntime(
            arbiter: try InputArbiter(), source: packetSource(), capacitySamples: Self.queueCapacitySamples,
            inputBudget: inputBudget, sessionBudget: sessionBudget, lifecycle: lifecycle, makeSTT: makeSTT)
    }

    func holdNextOpening(until gate: SettlementLatch) {
        state.withLock { $0.openGate = gate }
    }

    func holdNextClosing(until gate: SettlementLatch) {
        state.withLock { $0.closeGate = gate }
    }

    func fail(_ failure: EngineFailure) {
        state.withLock { $0.capture }?.finish(failure)
    }

    func reportLoss(of uid: String) -> Bool {
        let report = state.withLock { $0.reportDeviceEvent }
        return report?(.deviceLost(AudioDevice(id: uid, name: uid))) ?? false
    }

    @discardableResult
    func deliver(_ samples: [Float], capturedAt: UInt64? = nil) -> Bool {
        let capturedAt = capturedAt ?? clock()
        return state.withLock { state in
            guard let capture = state.capture else { return false }
            capture.deliver(samples, state.nextSample, capturedAt)
            state.nextSample += Int64(samples.count)
            return true
        }
    }

    func devices() async throws(EngineFailure) -> [AudioDevice] { [] }
    func setPreferredDevice(_ selection: AudioDeviceSelection) async {}
    func boundDeviceUID() async -> String? { isOpen ? uid : nil }
    func deviceEvents() -> AsyncStream<AudioDeviceEvent> {
        let (events, continuation) = AsyncStream<AudioDeviceEvent>.makeStream()
        state.withLock { state in
            state.reportDeviceEvent = { event in
                guard case .enqueued = continuation.yield(event) else { return false }
                return true
            }
        }
        return events
    }

    func push(_ samples: [Float]) async -> Bool { false }

    func start() async throws(EngineFailure) -> AsyncStream<AudioChunk> {
        await start(filter: { chunk, _ in chunk })
    }

    func stop() async {
        let gate = state.withLock { state in
            defer { state.closeGate = nil }
            return state.closeGate
        }
        await gate?.wait()
        let capture = state.withLock { state in
            defer { state.capture = nil }
            return state.capture
        }
        capture?.finish(nil)
    }

    private func start(
        filter: @escaping @Sendable (AudioChunk, UInt64) -> AudioChunk?
    ) async -> AsyncStream<AudioChunk> {
        let (stream, continuation) = AsyncStream<AudioChunk>.makeStream()
        await open { _ in
            Capture(
                deliver: { samples, startSample, capturedAt in
                    let chunk = AudioChunk(samples: samples, startSample: startSample)
                    guard let kept = filter(chunk, AudioConvertNanosToHostTime(capturedAt)) else { return }
                    continuation.yield(kept)
                },
                finish: { _ in continuation.finish() })
        }
        return stream
    }

    private func packetSource() -> InputPacketSource {
        InputPacketSource(
            devices: { [] },
            observeDevices: { recipient in
                self.state.withLock { state in
                    state.reportDeviceEvent = { event in
                        guard let deliver = recipient() else { return false }
                        deliver(event)
                        return true
                    }
                }
                return { self.state.withLock { $0.reportDeviceEvent = nil } }
            },
            route: { _ in
                InputPacketSource.Route(deviceUID: self.uid, open: { _ in await self.startPackets() })
            },
            select: { _ in },
            stop: { await self.stop() },
            now: clock)
    }

    private func startPackets() async -> InputPacketSource.Packets {
        let (stream, continuation) = InputPacketSource.Packets.makeStream()
        await open { [uid] opening in
            Capture(
                deliver: { samples, startSample, capturedAt in
                    continuation.yield(
                        TimestampedInputPacket(
                            samples: samples, startSample: startSample, captureNanoseconds: capturedAt,
                            graphEpoch: UInt64(opening), deviceUID: uid))
                },
                finish: { continuation.finish(throwing: $0) })
        }
        return stream
    }

    private func open(_ makeCapture: (_ opening: Int) -> Capture) async {
        let (opening, gate) = state.withLock { state in
            defer { state.openGate = nil }
            state.openings += 1
            return (state.openings, state.openGate)
        }
        await gate?.wait()
        let capture = makeCapture(opening)
        let wasOpen = state.withLock { state in
            defer {
                state.capture = capture
                state.nextSample = 0
            }
            return state.capture != nil
        }
        if wasOpen { Issue.record("a second capture opened on a microphone already in use") }
    }
}
