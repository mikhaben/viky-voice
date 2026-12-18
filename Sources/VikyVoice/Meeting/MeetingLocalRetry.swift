import VikyEngineCore

extension MeetingEntry {
    @MainActor
    func localReplayProvider(installed: Set<String>) -> MeetingProviderSnapshot? {
        let options = effectiveProcessing
        guard hasRecoveryAudio, !provider.processesAudioLocally,
            !options.cleanupEnabled || options.cleanupProvider == .local,
            options.summaryModelID == nil || options.summaryProvider == .local,
            !installed.isEmpty
        else { return nil }
        let id = LocalModelStore.firstDownloadedInCatalogOrder(installed)
        let label = LocalModelStore.models.first { $0.id == id }?.displayName ?? id
        return MeetingProviderSnapshot(
            speechProvider: .local, model: id, modelLabel: label,
            language: provider.language, vocabulary: provider.vocabulary ?? [])
    }
}

extension MeetingCoordinator {
    func onDeviceRetryProvider(for entry: MeetingEntry) -> MeetingProviderSnapshot? {
        entry.localReplayProvider(installed: LocalModelStore.shared.downloadedModelIDs)
    }
}
