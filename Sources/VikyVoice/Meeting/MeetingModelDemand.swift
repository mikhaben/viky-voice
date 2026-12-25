struct MeetingModelDemand: Equatable {
    let localSTTModelIDs: Set<String>
    let usesSpeakerModels: Bool

    init(snapshots: [(provider: MeetingProviderSnapshot, processing: MeetingProcessingSnapshot)]) {
        localSTTModelIDs = Set(snapshots.filter(\.provider.processesAudioLocally).map(\.provider.model))
        usesSpeakerModels = snapshots.contains { $0.processing.speakerLabels }
    }
}
