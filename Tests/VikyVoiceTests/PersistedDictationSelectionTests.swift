import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Persisted dictation selection reaches the take", .serialized, IsolatedSettings())
struct PersistedDictationSelectionTests {
    @MainActor
    @Test(
        "raw strings persisted for a local model pass preflight and reach the take's config",
        arguments: [
            "openai_whisper-large-v3-v20240930_turbo_632MB",
            LocalModelStore.defaultModelID,
        ])
    func localSelectionSurvivesPersistence(model: String) throws {
        let folder = LocalModelStore.modelFolderURL(for: model)
        try TestDataRoot.requireInside(folder)
        let bundles =
            LocalModelStore.engine(for: model) == .whisperKit
            ? ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"] : ["Encoder.mlmodelc"]
        for name in bundles {
            try FileManager.default.createDirectory(
                at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: folder) }

        let (preflight, config) = snapshot(persisting: [
            SettingsKeys.sttProvider: "local",
            SettingsKeys.sttModel: model,
            SettingsKeys.languageHint: "uk",
        ])

        #expect(preflight == nil)
        #expect(config.provider == .local)
        #expect(config.model == model)
        #expect(config.languageHint == .uk)
        #expect(config.localModelIsDownloaded)
        #expect(config.localModelDirectory == folder)
        let route = try STTEngineFactory.route(for: config)
        switch LocalModelStore.engine(for: model) {
        case .whisperKit:
            #expect(route.construction == .whisperKit(directory: folder))
            #expect(config.hints.language == "uk")
        case .parakeet:
            #expect(route.construction == .parakeet(directory: folder))
        case .cohere:
            Issue.record("no Cohere case in this table")
        }
    }

    @MainActor
    @Test("a persisted cloud provider stays that provider rather than falling back to local")
    func cloudSelectionSurvivesPersistence() throws {
        let (preflight, config) = snapshot(persisting: [
            SettingsKeys.sttProvider: "custom",
            SettingsKeys.customBaseURL: "http://127.0.0.1:9000/v1",
            SettingsKeys.customModelID: "test-model",
            SettingsKeys.languageHint: "de",
        ])

        #expect(preflight == nil)
        #expect(config.provider == .custom)
        #expect(config.languageHint == .de)
        #expect(config.localModelIsDownloaded == false)
        #expect(try STTEngineFactory.route(for: config).specification.adapter == .openAICompatible)
    }

    @MainActor
    @Test("persisted retired OpenAI model migrates while replaced active Scribe v2 stays selected")
    func persistedSTTModelsMigrateOrStay() {
        Keychain.$backend.withValue(InMemoryKeychain()) {
            let (_, openAIConfig) = snapshot(persisting: [
                SettingsKeys.sttProvider: "openai",
                SettingsKeys.sttModel: "whisper-1",
            ])
            #expect(openAIConfig.model == "gpt-transcribe")

            let (_, scribeConfig) = snapshot(persisting: [
                SettingsKeys.sttProvider: "elevenLabs",
                SettingsKeys.sttModel: "scribe_v2",
            ])
            #expect(scribeConfig.model == "scribe_v2")
        }
    }

    @MainActor
    private func snapshot(persisting values: [String: String]) -> (preflight: String?, config: DictationConfig) {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(playSystemSound: { _ in }, store: fixture.store)
        let settings = SettingsScratch()
        defer { settings.restore() }
        for (key, value) in values { settings.set(value, for: key) }
        let preflight = appState.providerPreflightError().map { "\($0)" }
        return (preflight, appState.dictationConfig(snippets: []))
    }
}
