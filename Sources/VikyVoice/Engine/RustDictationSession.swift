import VikyEngineCore
import VikyRust

@MainActor
final class RustDictationSession: DictationSessionProtocol {
    enum Microphone {
        case leased(LeasedAudioInput)
        case listening(SpeechUtterance, RustVoiceActivityMonitor)

        var input: any AudioInput {
            switch self {
            case .leased(let input): input
            case .listening(let utterance, _): utterance
            }
        }
    }

    let events: AsyncStream<EngineEvent>
    private let session: RustSession
    private let microphone: Microphone
    private let handoff: MicrophoneHandoff
    private var modelLease: ModelLease?

    init(
        config: DictationConfig, microphone: Microphone, stt: (any STTEngine)?, modelLease: ModelLease?,
        budget: SessionBudget, handoff: MicrophoneHandoff
    ) async throws {
        if case .leased(let input) = microphone {
            await handoff.waitForEarlierTakes()
            await input.setPreferredDevice(config.inputDevice)
        }
        let session = try RustSession(
            modules: EngineModules(audio: microphone.input, stt: stt), policy: config.policy, budget: budget)
        events = await session.events()
        self.session = session
        self.microphone = microphone
        self.handoff = handoff
        self.modelLease = modelLease
    }

    func boundInputDeviceUID() async -> String? {
        await microphone.input.boundDeviceUID()
    }

    func send(_ command: EngineCommand) async {
        switch (microphone, command) {
        case (.leased, .startTurn):
            let opened = handoff.begin()
            await session.send(command)
            opened.settle()
        case (.listening(_, let monitor), .stopTurn):
            await monitor.finishClosing()
            await session.send(command)
        default:
            await session.send(command)
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? {
        await session.takeAudio(for: turn)
    }

    func setCapturePaused(_ paused: Bool) -> Bool {
        switch microphone {
        case .leased(let input): input.setPaused(paused)
        case .listening(_, let monitor): monitor.setPaused(paused)
        }
    }

    func shutdown() async {
        defer { modelLease = nil }
        guard case .leased = microphone else { return await session.shutdown() }
        let closed = handoff.begin()
        await session.shutdown()
        closed.settle()
    }
}

@MainActor
final class MicrophoneHandoff {
    private var transitions: [SettlementLatch] = []

    func begin() -> SettlementLatch {
        let transition = SettlementLatch()
        transitions.removeAll { $0.isSettled }
        transitions.append(transition)
        return transition
    }

    func waitForEarlierTakes() async {
        while let transition = transitions.first(where: { !$0.isSettled }) { await transition.wait() }
    }
}

@MainActor
final class RustDictationRuntime {
    let handoff = MicrophoneHandoff()
    private let arbiter: InputArbiter
    private let source: InputPacketSource
    private let capacitySamples: Int
    private let inputBudget: AudioSampleBudget?
    private let sessionBudget: SessionBudget
    private let lifecycle: ModelLifecycle
    private let makeSTT: DictationAssembly.MakeSTT

    init(
        arbiter: InputArbiter,
        source: InputPacketSource = InputPacketSource(DictationSessionFactory.sharedInput),
        capacitySamples: Int,
        inputBudget: AudioSampleBudget? = nil,
        sessionBudget: SessionBudget,
        lifecycle: ModelLifecycle = .production,
        makeSTT: DictationAssembly.MakeSTT? = nil
    ) {
        self.arbiter = arbiter
        self.source = source
        self.capacitySamples = capacitySamples
        self.inputBudget = inputBudget
        self.sessionBudget = sessionBudget
        self.lifecycle = lifecycle
        self.makeSTT = makeSTT ?? { try STTEngineFactory.makeRust($0, lifecycle: lifecycle) }
    }

    var assembly: DictationAssembly {
        makeAssembly { [arbiter, source, capacitySamples, inputBudget] in
            .leased(
                try LeasedAudioInput(
                    arbiter: arbiter, source: source, capacitySamples: capacitySamples, within: inputBudget))
        }
    }

    func makeSpeechMonitor() throws(EngineFailure) -> SpeechMonitor {
        try SpeechMonitor(
            arbiter: arbiter, source: source, capacitySamples: capacitySamples,
            policy: RustVoiceActivityMonitor.policy, within: inputBudget)
    }

    func openSession(
        _ config: DictationConfig, on microphone: RustDictationSession.Microphone
    ) async throws -> any DictationSessionProtocol {
        try await DictationSessionFactory.make(config, assembly: makeAssembly { microphone })
    }

    private func makeAssembly(
        on makeMicrophone: @escaping @MainActor @Sendable () throws -> RustDictationSession.Microphone
    ) -> DictationAssembly {
        DictationAssembly(makeSTT: makeSTT) { [sessionBudget, handoff, lifecycle] config, stt in
            let usesLocalModel = stt != nil && config.provider == .local
            let modelLease =
                usesLocalModel ? try await lifecycle.acquire(ModelProvisioners.stt(for: config.model)) : nil
            return try await RustDictationSession(
                config: config, microphone: makeMicrophone(), stt: stt, modelLease: modelLease,
                budget: sessionBudget, handoff: handoff)
        }
    }
}

extension DictationAssembly {
    @MainActor
    static func rust(
        arbiter: InputArbiter,
        source: InputPacketSource = InputPacketSource(DictationSessionFactory.sharedInput),
        capacitySamples: Int,
        inputBudget: AudioSampleBudget? = nil,
        sessionBudget: SessionBudget,
        lifecycle: ModelLifecycle = .production,
        makeSTT: MakeSTT? = nil
    ) -> DictationAssembly {
        RustDictationRuntime(
            arbiter: arbiter, source: source, capacitySamples: capacitySamples, inputBudget: inputBudget,
            sessionBudget: sessionBudget, lifecycle: lifecycle, makeSTT: makeSTT
        ).assembly
    }
}
