import Foundation

extension AppState {
    static let meetingModelInUse = "In use by the current meeting — delete it once the meeting has finished processing."
    static let dictationModelInUse = "In use by the current dictation — delete it once the dictation finishes."
    static let dictationStarting = "A dictation is starting — delete it once it has started."

    func localModelDeletionBlockedReason(for modelID: String) -> String? {
        if let coordinator = meetingCoordinator {
            guard let demand = coordinator.modelDemand else { return Self.meetingModelInUse }
            if demand.localSTTModelIDs.contains(modelID) { return Self.meetingModelInUse }
        }
        guard let inUse = dictationLocalModelIDsInUse else { return Self.dictationStarting }
        return inUse.contains(modelID) ? Self.dictationModelInUse : nil
    }

    func speakerModelDeletionBlockedReason(for model: MeetingSpeakerModelStore.Model) -> String? {
        guard let coordinator = meetingCoordinator else { return nil }
        guard let demand = coordinator.modelDemand else { return Self.meetingModelInUse }
        return demand.usesSpeakerModels ? Self.meetingModelInUse : nil
    }

    static func dictationLocalModelIDs(
        awaitingConfig: Bool, configs: [DictationConfig], hasJobWithoutConfig: Bool, warming: String?,
        retranscribing: [String]
    ) -> Set<String>? {
        if awaitingConfig || hasJobWithoutConfig { return nil }
        var ids = Set(retranscribing)
        if let warming { ids.insert(warming) }
        ids.formUnion(configs.filter { $0.provider == .local }.map(\.model))
        return ids
    }
}
