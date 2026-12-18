import Foundation
import VikyEngineCore

struct MeetingProcessingSnapshot: Codable, Sendable, Equatable {
    let speakerLabels: Bool
    let cleanupEnabled: Bool
    let cleanupProvider: TransformProviderKind
    let cleanupModel: String
    var summaryModelID: String? = nil
    var summaryProviderID: String? = nil
    var summaryKeychainAccount: String? = nil
    var speakerMemory: Bool? = nil

    var summaryProvider: TransformProviderKind? {
        guard let summaryProviderID else { return .local }
        return TransformProviderKind(rawValue: summaryProviderID)
    }

    private enum CodingKeys: String, CodingKey {
        case speakerLabels, cleanupEnabled, cleanupProvider, cleanupModel, summaryModelID, summaryKeychainAccount
        case speakerMemory
        case summaryProviderID = "summaryProvider"
    }

    var summaryRoute: MeetingSummaryRoute? {
        guard let model = summaryModelID, let provider = summaryProvider else { return nil }
        return MeetingSummaryRoute(
            provider: provider, model: model,
            keychainAccount: summaryKeychainAccount ?? provider.keychainAccount)
    }

    var cleanupConfiguration: MeetingCleanupConfiguration? {
        cleanupEnabled ? MeetingCleanupConfiguration(provider: cleanupProvider, model: cleanupModel) : nil
    }

    static func current(defaults: UserDefaults = SettingsPreferences.defaults) -> Self {
        let cleanup = MeetingCleanupConfiguration.current(defaults: defaults)
        return Self(
            speakerLabels: true,
            cleanupEnabled: cleanup != nil,
            cleanupProvider: cleanup?.provider ?? SettingsDefaults.meetingCleanupProvider,
            cleanupModel: cleanup?.model ?? SettingsDefaults.meetingCleanupModel,
            summaryModelID: defaults.setting(
                SettingsKeys.meetingSummaryEnabled, default: SettingsDefaults.meetingSummaryEnabled)
                ? defaults.setting(SettingsKeys.meetingSummaryModel, default: SettingsDefaults.meetingSummaryModel)
                : nil,
            summaryProviderID: defaults.string(forKey: SettingsKeys.meetingSummaryProvider)
                ?? SettingsDefaults.meetingSummaryProvider.rawValue,
            summaryKeychainAccount: TransformProviderKind(
                rawValue: defaults.string(forKey: SettingsKeys.meetingSummaryProvider)
                    ?? SettingsDefaults.meetingSummaryProvider.rawValue)?.keychainAccount)
    }

    static func legacy(for provider: MeetingProviderSnapshot) -> Self {
        Self(
            speakerLabels: provider.processesAudioLocally, cleanupEnabled: false,
            cleanupProvider: SettingsDefaults.meetingCleanupProvider, cleanupModel: SettingsDefaults.meetingCleanupModel
        )
    }
}

extension MeetingEntry {
    var effectiveProcessing: MeetingProcessingSnapshot {
        processing ?? .legacy(for: provider)
    }
}
