import VikyEngineAppleAudio
import VikyEngineAppleMeeting
import VikyEngineAppleSTT
import VikyEngineCore
import VikyRust
import VikyRustAppleMeeting

extension RustMeetingSession: MeetingSessionProtocol {}

extension MeetingAssembly {
    static func rust(
        makeSystem: @escaping @Sendable () -> any SystemAudioInput = { AppleSystemAudioInput() },
        makeMicrophone: @escaping @Sendable () -> any MeetingMicrophoneInput = { AppleAudioInput() },
        lifecycle: ModelLifecycle = .production,
        makeSTT: (@Sendable (MeetingProviderSnapshot) throws -> any STTEngine)? = nil,
        makeDecoder: MakeDecoder? = nil
    ) -> MeetingAssembly {
        let makeDecoder = makeDecoder ?? { MeetingEngineFactory.rustBatchDecoder(for: $0, lifecycle: lifecycle) }
        let dependencies = MeetingEngineFactory.Dependencies(
            makeSystem: makeSystem, makeMicrophone: makeMicrophone,
            makeSTT: makeSTT ?? { try MeetingEngineFactory.rustSpeechEngine(for: $0, lifecycle: lifecycle) },
            makeSession: { modules, finalizationDeadline in
                try RustMeetingSession(
                    modules: RustMeetingModules(apple: modules), finalizationDeadline: finalizationDeadline)
            })
        return MeetingAssembly(
            makeControlledSession: { snapshot, microphone, labelling, captureGate in
                try snapshot.readingKeyOnce {
                    let labelling = labelling.flatMap { $0.decoding(with: makeDecoder(snapshot)) }
                    return LeasedMeetingSession(
                        try MeetingEngineFactory.make(
                            snapshot: snapshot, microphone: microphone, labelling: labelling,
                            dependencies: dependencies, captureGate: captureGate),
                        routes: ModelProvisioners.meetingRoutes(for: snapshot, labelling: labelling),
                        lifecycle: lifecycle)
                }
            },
            makeDecoder: makeDecoder,
            transcripts: .rust,
            speakerPasses: .rust.leasing(from: lifecycle),
            lifecycle: lifecycle)
    }
}

extension MeetingSpeakerPasses {
    static let rust = MeetingSpeakerPasses(
        diarizerInstalled: onDevice.diarizerInstalled,
        label: { request, makeDecoder, progress in
            try await RustMeetingEnhancer(
                makeDecoder: makeDecoder, maxTurnSeconds: ParakeetSTTEngine.previewBudgetSeconds
            ).run(request, progress: progress)
        },
        repairSeams: { segments, archives, makeDecoder, vocabulary in
            await RustMeetingEnhancer(
                makeDecoder: makeDecoder, maxTurnSeconds: ParakeetSTTEngine.previewBudgetSeconds
            ).repairSeams(
                segments, archives: archives, gridSeconds: RustMeetingSession.labelGridSeconds,
                vocabulary: vocabulary)
        })
}

extension MeetingTranscriptProjection {
    static let rust = MeetingTranscriptProjection(
        openLive: {
            let transcript = try RustMeetingTranscript(gridSeconds: RustMeetingSession.labelGridSeconds)
            return Live(
                addRaw: { try transcript.add(raw: $0) }, addWindow: { try transcript.add(window: $0) },
                renameSpeaker: { try transcript.renameSpeaker(from: $0, to: $1) })
        },
        mergeSaved: { try $0.mergingLabelledWindows() })
}

extension MeetingEngineFactory {
    static func rustSpeechEngine(
        for snapshot: MeetingProviderSnapshot, lifecycle: ModelLifecycle = .production
    ) throws -> any STTEngine {
        try snapshot.validateSpeech()
        switch snapshot.provider {
        case .localParakeet:
            return STTEngineFactory.leasedRust(
                .parakeet(modelsDirectory: LocalModelPaths.folderURL(for: snapshot.model, engine: .parakeet)),
                modelID: snapshot.model, hints: snapshot.recognitionHints, streaming: true, lifecycle: lifecycle)
        case .catalog:
            return try STTEngineFactory.makeRust(snapshot.speechConfiguration(), lifecycle: lifecycle)
        case .openAIRealtime:
            return RustRealtimeSTTEngine(
                apiKey: snapshot.storedAPIKey(), model: snapshot.model, language: snapshot.language)
        }
    }

    static func rustBatchDecoder(
        for snapshot: MeetingProviderSnapshot, lifecycle: ModelLifecycle = .production
    ) -> MeetingEnhancer.DecoderFactory? {
        guard let spec = batchDecoderSpec(for: snapshot) else { return nil }
        let hints = snapshot.recognitionHints
        switch spec {
        case .parakeet(let modelsDirectory):
            let modelID = snapshot.model
            return {
                STTEngineFactory.leasedRust(
                    .parakeet(modelsDirectory: modelsDirectory), modelID: modelID, hints: hints, lifecycle: lifecycle)
            }
        case .openAI(let model):
            let key = snapshot.storedAPIKey()
            return {
                guard !key.isEmpty else { throw MeetingProviderError.missingOpenAIKey }
                return RustCloudSTTEngine(
                    route: .openAICompatible(.openAI, baseURL: ProviderEndpoints.openAI, model: model), apiKey: key,
                    hints: hints)
            }
        case .catalog:
            guard let config = try? snapshot.speechConfiguration() else { return nil }
            guard config.provider != .local else {
                return { try STTEngineFactory.makeRust(config, lifecycle: lifecycle) }
            }
            return snapshot.readingKeyOnce { () -> MeetingEnhancer.DecoderFactory in
                let key = snapshot.storedAPIKey()
                let engine = Result { try STTEngineFactory.makeRust(config) }
                return {
                    if config.provider.needsAPIKey, key.isEmpty {
                        throw TranscriptionError.missingAPIKey(config.provider.label)
                    }
                    return try engine.get()
                }
            }
        }
    }
}

extension MeetingProviderSnapshot {
    fileprivate var recognitionHints: STTHintStore {
        STTHintStore(STTHints(language: language, terms: vocabulary ?? []))
    }
}
