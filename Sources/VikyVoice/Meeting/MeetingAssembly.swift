import VikyEngineAppleMeeting
import VikyEngineCore

struct MeetingAssembly: Sendable {
    typealias MakeSession =
        @Sendable (
            MeetingProviderSnapshot, AudioDeviceSelection, MeetingLabellingModules?
        ) throws -> any MeetingSessionProtocol
    typealias MakeControlledSession =
        @Sendable (
            MeetingProviderSnapshot, AudioDeviceSelection, MeetingLabellingModules?, MeetingCaptureGate?
        ) throws -> any MeetingSessionProtocol
    typealias MakeDecoder = @Sendable (MeetingProviderSnapshot) -> MeetingEnhancer.DecoderFactory?

    private let makeControlledSession: MakeControlledSession
    let makeDecoder: MakeDecoder
    let transcripts: MeetingTranscriptProjection
    var speakerPasses = MeetingSpeakerPasses.production
    var lifecycle = ModelLifecycle.production

    init(
        makeSession: @escaping MakeSession, makeDecoder: @escaping MakeDecoder, transcripts: MeetingTranscriptProjection
    ) {
        self.init(
            makeControlledSession: { snapshot, microphone, labelling, _ in
                try makeSession(snapshot, microphone, labelling)
            }, makeDecoder: makeDecoder, transcripts: transcripts)
    }

    init(
        makeControlledSession: @escaping MakeControlledSession, makeDecoder: @escaping MakeDecoder,
        transcripts: MeetingTranscriptProjection, speakerPasses: MeetingSpeakerPasses = .production,
        lifecycle: ModelLifecycle = .production
    ) {
        self.makeControlledSession = makeControlledSession
        self.makeDecoder = makeDecoder
        self.transcripts = transcripts
        self.speakerPasses = speakerPasses
        self.lifecycle = lifecycle
    }

    func makeSession(
        _ snapshot: MeetingProviderSnapshot, _ microphone: AudioDeviceSelection, _ labelling: MeetingLabellingModules?,
        captureGate: MeetingCaptureGate? = nil
    ) throws -> any MeetingSessionProtocol {
        try makeControlledSession(snapshot, microphone, labelling, captureGate)
    }

    static let production = swift()

    static func swift(
        dependencies: MeetingEngineFactory.Dependencies? = nil,
        makeDecoder: @escaping MakeDecoder = { MeetingEngineFactory.batchDecoder(for: $0) }
    ) -> MeetingAssembly {
        MeetingAssembly(
            makeControlledSession: { snapshot, microphone, labelling, captureGate in
                try snapshot.readingKeyOnce {
                    LeasedMeetingSession(
                        try MeetingEngineFactory.make(
                            snapshot: snapshot, microphone: microphone,
                            labelling: labelling.flatMap { $0.decoding(with: makeDecoder(snapshot)) },
                            dependencies: dependencies, captureGate: captureGate),
                        routes: [], lifecycle: .engine)
                }
            },
            makeDecoder: makeDecoder, transcripts: .swift)
    }
}

extension MeetingLabellingModules {
    func decoding(with makeDecoder: MeetingEnhancer.DecoderFactory?) -> MeetingLabellingModules? {
        makeDecoder.map {
            MeetingLabellingModules(
                diarizerRootDirectory: diarizerRootDirectory, embedderModelsDirectory: embedderModelsDirectory,
                makeDecoder: $0, vocabulary: vocabulary)
        }
    }
}
