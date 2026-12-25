import Foundation
import Testing
import VikyEngineAppleSTT
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MeetingSpeechSelectionTests {
    private func defaults() throws -> (String, UserDefaults) {
        TestDataRoot.activate()
        let name = "meeting-speech-\(UUID().uuidString)"
        return (name, try #require(UserDefaults(suiteName: name)))
    }

    @Test func everyNormalCloudProviderUsesTheActualDictationFactoryAndNeverRealtime() throws {
        for provider in STTProviderKind.allCases where provider != .local {
            let model = provider == .custom ? "operator/custom-asr" : TranscriptionCatalog.defaultModel(for: provider)
            let snapshot = MeetingProviderSnapshot(
                speechProvider: provider, model: model, modelLabel: model,
                language: "en", vocabulary: ["Ana", "Viky"], customBaseURL: "http://127.0.0.1:9999/v1",
                compressUploads: false)
            let config = try snapshot.speechConfiguration()
            let adapter = try MeetingEngineFactory.speechEngine(for: snapshot, apiKey: "synthetic-only")
            #expect(adapter.capabilities.streaming == false)
            #expect(snapshot.requiresArchive)
            #expect(!(adapter is OpenAIRealtimeSTTEngine))
            #expect(
                try STTEngineFactory.route(for: config)
                    == MeetingEngineFactory.batchDecoderSpec(for: snapshot).flatMap {
                        if case .catalog(let route) = $0 { return route }
                        return nil
                    })
            #expect(config.model == model)
            #expect(config.hints.terms == ["Ana", "Viky"])
            #expect(config.hints.context.isEmpty)
            #expect(config.compressUploads == false)
            #expect(config.keychainAccount == provider.keychainAccount)
        }
    }

    @Test("a saved meeting keeps the Scribe model it captured", arguments: ["scribe_v2", "scribe_v3"])
    func capturedScribeModelSurvivesPersistence(model: String) throws {
        let captured = MeetingProviderSnapshot(
            speechProvider: .elevenLabs, model: model, modelLabel: model, language: nil, vocabulary: [])
        let saved = try JSONDecoder().decode(MeetingProviderSnapshot.self, from: JSONEncoder().encode(captured))
        guard case .catalog(let route) = MeetingEngineFactory.batchDecoderSpec(for: saved) else {
            Issue.record("the saved ElevenLabs meeting lost its catalog route")
            return
        }
        #expect(route.construction == .elevenLabs(model: model))
    }

    @Test func allLocalFamiliesKeepTheirExactDirectoryAndLiveCapability() throws {
        for model in LocalModelStore.models {
            let snapshot = MeetingProviderSnapshot(
                speechProvider: .local, model: model.id, modelLabel: model.displayName,
                language: nil, vocabulary: [])
            let config = try snapshot.speechConfiguration()
            #expect(config.model == model.id)
            #expect(config.localEngine == model.engine)
            #expect(config.localModelDirectory == LocalModelPaths.folderURL(for: model.id, engine: model.engine))
            #expect(snapshot.requiresArchive == (model.engine != .parakeet))
            #expect(config.sttStreaming == (model.engine == .parakeet))
            #expect(MeetingModelDemand(snapshots: [(snapshot, .legacy(for: snapshot))]).localSTTModelIDs == [model.id])
        }
        let model = "operator/whisper|variant"
        let custom = MeetingProviderSnapshot(
            speechProvider: .local, model: model, modelLabel: "Own Whisper", language: nil, vocabulary: [])
        #expect(try custom.speechConfiguration().localEngine == .whisperKit)
        #expect(custom.model == model)
    }

    @Test func capturedCustomRouteRoundTripsWithoutFollowingChangedSettingsOrAccounts() async throws {
        let (name, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("http://127.0.0.1:9999/v1", forKey: SettingsKeys.meetingCustomBaseURL)
        defaults.set("operator/custom-asr", forKey: SettingsKeys.meetingCustomModelID)
        defaults.set(false, forKey: SettingsKeys.compressUploads)
        defaults.set("Ana, Viky", forKey: SettingsKeys.personalizationVocabulary)
        defaults.set(true, forKey: SettingsKeys.personalizationVocabularyMigrated)
        let captured = MeetingEngineFactory.snapshot(defaults: defaults)
        defaults.set(STTProviderKind.openai.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("changed", forKey: SettingsKeys.meetingCustomBaseURL)
        let data = try JSONEncoder().encode(captured)
        let saved = try JSONDecoder().decode(MeetingProviderSnapshot.self, from: data)
        #expect(saved == captured)
        #expect(saved.customBaseURL == "http://127.0.0.1:9999/v1")
        #expect(saved.model == "operator/custom-asr")
        #expect(saved.keychainAccount == KeychainAccounts.custom)
        #expect(saved.compressUploads == false)
        #expect(saved.vocabulary == ["Ana", "Viky"])
        let consent = MeetingStartConfiguration(
            provider: saved, microphone: .systemDefault,
            processing: .init(
                speakerLabels: true, cleanupEnabled: false, cleanupProvider: .local, cleanupModel: "unused")
        ).consentMessage
        #expect(consent.contains("after Stop, not during recording"))
        #expect(consent.contains("127.0.0.1:9999"))
        #expect(!saved.processesAudioLocally)
        var cloud = MeetingProviderSnapshot(
            speechProvider: .openai, model: "gpt-transcribe", modelLabel: "Captured", language: nil, vocabulary: [])
        cloud.keychainAccount = "captured-missing-account"
        let backend = InMemoryKeychain()
        Keychain.$backend.withValue(backend) {
            do {
                _ = try MeetingEngineFactory.speechEngine(for: cloud)
                Issue.record("Missing captured key was substituted")
            } catch { #expect(error.localizedDescription.contains("OpenAI")) }
        }
        #expect(backend.calls == ["read captured-missing-account"])
    }

    @Test func legacySparseSettingsAndUnknownIdentitiesNeverBecomeAnotherModel() throws {
        let (name, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = MeetingEngineFactory.snapshot(defaults: defaults)
        #expect(legacy.provider == .localParakeet)
        #expect(legacy.model == LocalModelClassification.parakeetModelID)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("ignored-new-normal-model", forKey: SettingsKeys.meetingModel)
        let realtime = MeetingEngineFactory.snapshot(defaults: defaults)
        #expect(realtime.model == "gpt-live-transcribe")
        #expect(!realtime.requiresArchive)
        #expect(MeetingEngineFactory.batchDecoderSpec(for: realtime) == .openAI(model: "gpt-transcribe"))
        var unknown = MeetingProviderSnapshot(
            speechProvider: .local, model: "not-installed-whisper", modelLabel: "Missing selected Whisper",
            language: nil, vocabulary: [])
        do {
            _ = try MeetingEngineFactory.speechEngine(for: unknown)
            Issue.record("Missing model was substituted")
        } catch { #expect(error.localizedDescription.contains("Missing selected Whisper")) }
        unknown.speechProviderID = "future-provider"
        let saved = try JSONDecoder().decode(MeetingProviderSnapshot.self, from: JSONEncoder().encode(unknown))
        #expect(saved.speechProviderID == "future-provider")
        #expect(throws: (any Error).self) { try saved.speechConfiguration() }
        unknown.speechProviderID = STTProviderKind.local.rawValue
        unknown.localEngineID = "future-local-engine"
        #expect(throws: (any Error).self) { try unknown.speechConfiguration() }
        let old = try JSONDecoder().decode(MeetingProviderSnapshot.self, from: JSONEncoder().encode(legacy))
        #expect(old == legacy)
        #expect(old.speechProviderID == nil)
    }

    @Test func snapshotMigratesRetiredModelsAndPreservesActiveReplacedOnes() throws {
        let (name, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(STTProviderKind.openai.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("whisper-1", forKey: SettingsKeys.meetingModel)
        let migratedOpenAI = MeetingEngineFactory.snapshot(defaults: defaults)
        #expect(migratedOpenAI.model == "gpt-transcribe")
        #expect(migratedOpenAI.modelLabel == "GPT Transcribe")

        defaults.set(STTProviderKind.elevenLabs.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("scribe_v2", forKey: SettingsKeys.meetingModel)
        let preservedScribe = MeetingEngineFactory.snapshot(defaults: defaults)
        #expect(preservedScribe.model == "scribe_v2")
        #expect(preservedScribe.modelLabel == "Scribe v2")

        defaults.set(STTProviderKind.mistral.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("voxtral-mini-latest", forKey: SettingsKeys.meetingModel)
        let before = TranscriptionCatalog.mistralVoxtral2ShutdownDate.addingTimeInterval(-1)
        let beforeShutdown = MeetingEngineFactory.snapshot(defaults: defaults, now: before)
        #expect(beforeShutdown.model == "voxtral-mini-latest")
        #expect(beforeShutdown.modelLabel == "Voxtral Mini")

        let atShutdown = MeetingEngineFactory.snapshot(
            defaults: defaults, now: TranscriptionCatalog.mistralVoxtral2ShutdownDate)
        #expect(atShutdown.model == "voxtral-mini-transcribe-3-1")
        #expect(atShutdown.modelLabel == "Voxtral Mini Transcribe 3.1")
    }
}
