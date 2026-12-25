import Foundation
import MCP
import Testing

@testable import VikyVoice

@MainActor
struct SharedVocabularyTests {
    private func withDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let suite = "shared-vocabulary-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(defaults)
    }

    @Test func migrationIsOrderedExactAndPreservesLegacyRawValues() async throws {
        try await withDefaults { defaults in
            defaults.set(" Ana, ACME\nAna ", forKey: SettingsKeys.sttVocabulary)
            defaults.set("ACME, Bohdan, ana, ACME!", forKey: SettingsKeys.meetingVocabulary)
            #expect(
                VocabularyTerms.parse(SharedVocabulary.read(in: defaults)) == ["Ana", "ACME", "Bohdan", "ana", "ACME!"])
            #expect(defaults.string(forKey: SettingsKeys.sttVocabulary) == " Ana, ACME\nAna ")
            #expect(defaults.string(forKey: SettingsKeys.meetingVocabulary) == "ACME, Bohdan, ana, ACME!")
            SharedVocabulary.write("Ana", in: defaults)
            #expect(SharedVocabulary.read(in: defaults) == "Ana")
            SharedVocabulary.write("", in: defaults)
            #expect(SharedVocabulary.read(in: defaults).isEmpty)
        }
    }

    @Test func existingSharedValueIsNotOverwrittenByLegacyMigration() async throws {
        try await withDefaults { defaults in
            defaults.set("chosen", forKey: SettingsKeys.personalizationVocabulary)
            defaults.set("legacy", forKey: SettingsKeys.meetingVocabulary)
            #expect(SharedVocabulary.read(in: defaults) == "chosen")
            #expect(defaults.bool(forKey: SettingsKeys.personalizationVocabularyMigrated))
        }
    }

    @Test func mcpAndMeetingSnapshotsUseSharedTermsWithoutMeetingAboutYou() async throws {
        try await withDefaults { defaults in
            defaults.set("Ana,ACME", forKey: SettingsKeys.sttVocabulary)
            defaults.set("ACME,Bohdan", forKey: SettingsKeys.meetingVocabulary)
            defaults.set("DICTATION-ONLY-BACKGROUND", forKey: SettingsKeys.sttContextPrompt)
            let snapshot = SettingsSnapshot.current(defaults: defaults, activeTransformation: nil)
            #expect(VocabularyTerms.parse(snapshot.vocabulary) == ["Ana", "ACME", "Bohdan"])
            #expect(snapshot.context == "DICTATION-ONLY-BACKGROUND")
            let first = MeetingEngineFactory.snapshot(provider: .localParakeet, languageHint: .en, defaults: defaults)
            #expect(first.vocabulary == ["Ana", "ACME", "Bohdan"])
            let tool = MCPToolCatalog.setTranscriptionTool(appState: nil, defaults: defaults)
            let response = try await tool.run(["vocabulary": .string("Viky, NewName")])
            #expect(response.isError != true)
            #expect(SharedVocabulary.read(in: defaults) == "Viky, NewName")
            let next = MeetingEngineFactory.snapshot(provider: .localParakeet, languageHint: .en, defaults: defaults)
            #expect(next.vocabulary == ["Viky", "NewName"])
            #expect(first.vocabulary == ["Ana", "ACME", "Bohdan"])
            let encoded = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
            #expect(encoded.contains("DICTATION-ONLY-BACKGROUND") == false)
            #expect(defaults.string(forKey: SettingsKeys.sttVocabulary) == "Ana,ACME")
            #expect(defaults.string(forKey: SettingsKeys.meetingVocabulary) == "ACME,Bohdan")
        }
    }

    @Test func sparseEnabledCleanupKeepsItsEffectiveGroqSelection() async throws {
        try await withDefaults { defaults in
            defaults.set(true, forKey: SettingsKeys.meetingCleanupEnabled)
            let backend = InMemoryKeychain()
            Keychain.$backend.withValue(backend) {
                #expect(Keychain.set("synthetic", account: KeychainAccounts.groq))
                let implicit = MeetingCleanupConfiguration.current(defaults: defaults)
                #expect(implicit?.provider == .groq)
                #expect(implicit?.model == TranscriptionCatalog.defaultTransformModel(for: .groq))
                defaults.set("operator-custom-model", forKey: SettingsKeys.meetingCleanupModel)
                #expect(MeetingCleanupConfiguration.current(defaults: defaults)?.provider == .groq)
                #expect(MeetingCleanupConfiguration.current(defaults: defaults)?.model == "operator-custom-model")
            }
            #expect(defaults.object(forKey: SettingsKeys.meetingCleanupProvider) == nil)
        }
    }

    @Test func providerPresentationIsLocalFirstWithoutChangingCatalogOrder() {
        #expect(STTProviderKind.pickerOrder.first == .local)
        #expect(Array(STTProviderKind.pickerOrder.dropFirst()) == STTProviderKind.allCases.filter { $0 != .local })
        #expect(TransformProviderKind.pickerOrder.first == .local)
        #expect(
            Array(TransformProviderKind.pickerOrder.dropFirst())
                == TransformProviderKind.allCases.filter { $0 != .local })
        #expect(Pane.settings.contains(.personalization))
    }
}
