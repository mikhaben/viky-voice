import Foundation
import MCP
import Testing

@testable import VikyVoice

/// Records the summaries an approval hook is asked to approve, and the outcome it should return, so a
/// destructive tool's routing through the gate is observable without a real UI.
@MainActor
private final class ApprovalSpy {
    var summaries: [String] = []
    var outcome: MCPApprovalOutcome = .approved

    func approve(_ summary: String) async -> MCPApprovalOutcome {
        summaries.append(summary)
        return outcome
    }
}

/// Reference box a @MainActor approval-summary closure can flip so the test sees whether it ran.
private final class SummaryFlag {
    var value = false
}

@MainActor
@Suite("MCP tool registry")
struct MCPToolRegistryTests {
    /// A fresh private defaults suite so group toggles never race another parallel test through the
    /// shared standard defaults.
    private func freshDefaults() -> UserDefaults {
        let suite = UserDefaults(suiteName: "mcp-tool-registry-\(UUID().uuidString)")
        return suite ?? .standard
    }

    private func liveRegistry(
        defaults: UserDefaults, approval: MCPApprovalOutcome = .denied
    ) -> MCPToolRegistry {
        MCPToolRegistry.live(appState: nil, requestApproval: { _ in approval }, defaults: defaults)
    }

    @Test("a disabled group is absent from the listing and rejected at call")
    func disabledGroupHiddenAndRejected() async {
        let defaults = freshDefaults()  // no group flags set → settings/transformations/recordings off
        let registry = liveRegistry(defaults: defaults)

        let names = registry.listing(instructions: "").map(\.name)
        #expect(names.contains("speak"))  // the voice group is always on
        #expect(names.contains("get_settings") == false)
        #expect(names.contains("delete_recordings") == false)

        await #expect(throws: MCPError.self) {
            _ = try await registry.call(name: "get_settings", args: [:])
        }
    }

    @Test("enabling a group surfaces its tools in the listing")
    func enabledGroupVisible() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(true, forKey: SettingsKeys.mcpToolsRecordings)
        let registry = liveRegistry(defaults: defaults)

        let names = registry.listing(instructions: "").map(\.name)
        #expect(names.contains("get_settings"))
        #expect(names.contains("set_transcription"))
        #expect(names.contains("list_recordings"))
        #expect(names.contains("delete_recordings"))
        // A group left off stays hidden.
        #expect(names.contains("list_transformations") == false)
    }

    @Test("a destructive tool routes through the injected approval hook")
    func destructiveRoutesThroughApproval() async throws {
        let spy = ApprovalSpy()
        // The tool's own `run` just succeeds — the registry's `call()` is what must consult the
        // approval gate (with the tool's `approvalSummary`) *before* ever running it.
        let tool = MCPTool(
            name: "wipe",
            group: .recordings,
            tier: .destructive,
            annotations: Tool.Annotations(readOnlyHint: false, destructiveHint: true),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in "wipes" },
            approvalSummary: { _ in "wipe everything" },
            run: { _ in CallTool.Result(content: [.text(text: "done", annotations: nil, _meta: nil)]) }
        )
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsRecordings)
        let registry = MCPToolRegistry(
            tools: [tool], defaults: defaults, requestApproval: { await spy.approve($0) })

        let approved = try await registry.call(name: "wipe", args: [:])
        #expect(approved.isError != true)
        #expect(spy.summaries == ["wipe everything"])

        spy.outcome = .denied
        let denied = try await registry.call(name: "wipe", args: [:])
        #expect(denied.isError == true)
    }

    @Test("a busy approval gate rejects a destructive call before its summary can run")
    func busyGateRejectsBeforeSummary() async throws {
        // The summary may capture state for `run` (delete_recordings freezes its id set), so a
        // call doomed to `.busy` must be turned away before the summary executes — otherwise it
        // clobbers the parked call's capture.
        let summaryRan = SummaryFlag()
        let tool = MCPTool(
            name: "wipe",
            group: .recordings,
            tier: .destructive,
            annotations: Tool.Annotations(readOnlyHint: false, destructiveHint: true),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in "wipes" },
            approvalSummary: { _ in
                summaryRan.value = true
                return "wipe everything"
            },
            run: { _ in CallTool.Result(content: [.text(text: "done", annotations: nil, _meta: nil)]) }
        )
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsRecordings)
        let registry = MCPToolRegistry(
            tools: [tool], defaults: defaults,
            requestApproval: { _ in .approved },
            isApprovalPending: { true })

        let result = try await registry.call(name: "wipe", args: [:])
        #expect(result.isError == true)
        #expect(summaryRan.value == false)
    }

    @Test("set_transcription commits nothing when a later argument fails validation")
    func setTranscriptionIsAtomic() async throws {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.sttProvider)
        let groqModel = TranscriptionCatalog.defaultModel(for: .groq)
        defaults.set(groqModel, forKey: SettingsKeys.sttModel)
        let registry = liveRegistry(defaults: defaults, approval: .approved)

        // Valid provider, invalid language: the whole call must be rejected with nothing applied.
        let result = try await registry.call(
            name: "set_transcription", args: ["provider": "openai", "language": "zzz"])
        #expect(result.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.sttProvider) == STTProviderKind.groq.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.sttModel) == groqModel)
    }

    @Test(
        "set_transcription cannot change the model of a provider configured only in the app",
        arguments: [STTProviderKind.custom, .local], ["", "other-model"])
    func setTranscriptionLeavesAppOnlyModelsAlone(provider: STTProviderKind, model: String) async throws {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(provider.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("saved-model", forKey: SettingsKeys.sttModel)
        defaults.set("saved-custom-model", forKey: SettingsKeys.customModelID)
        let registry = liveRegistry(defaults: defaults, approval: .approved)

        let rejected = try await registry.call(
            name: "set_transcription", args: ["model": .string(model), "language": "en"])
        #expect(rejected.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.sttModel) == "saved-model")
        #expect(defaults.string(forKey: SettingsKeys.customModelID) == "saved-custom-model")
        #expect(defaults.string(forKey: SettingsKeys.languageHint) == nil)

        let accepted = try await registry.call(name: "set_transcription", args: ["language": "en"])
        #expect(accepted.isError != true)
        #expect(defaults.string(forKey: SettingsKeys.languageHint) == "en")
    }

    @Test("the real delete_recordings tool is annotated destructive, mirroring its tier")
    func deleteRecordingsIsDestructive() throws {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsRecordings)
        let registry = liveRegistry(defaults: defaults)

        let delete = try #require(registry.listing(instructions: "").first { $0.name == "delete_recordings" })
        #expect(delete.annotations.destructiveHint == true)
        #expect(delete.annotations.readOnlyHint == false)
        // The store routes deletions to Trash behind the `deleteToTrash` setting — the tool contract
        // must describe that, not claim permanent deletion.
        #expect(delete.description?.contains("Trash") == true)
    }

    @Test("the speak description embeds the user's response instructions verbatim")
    func speakDescriptionEmbedsInstructions() throws {
        let instructions = "Always answer in one short sentence."
        let registry = MCPToolRegistry.live(appState: nil, requestApproval: { _ in .denied })

        let speak = try #require(registry.listing(instructions: instructions).first { $0.name == "speak" })
        #expect(speak.description?.contains(instructions) == true)
        #expect(speak.description?.contains("IMPORTANT — the user requires:") == true)

        // With no instructions the steering clause is omitted.
        let plain = try #require(registry.listing(instructions: "").first { $0.name == "speak" })
        #expect(plain.description?.contains("IMPORTANT — the user requires:") == false)
    }

    @Test("speak resolves the TTS provider/model/voice from the injected defaults")
    func speakSelectionResolvesFromDefaults() {
        let defaults = freshDefaults()
        defaults.set(TTSProviderKind.openai.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gpt-realtime-2.1-mini", forKey: SettingsKeys.ttsModel)
        defaults.set("marin", forKey: SettingsKeys.ttsVoice)

        let selection = MCPToolCatalog.resolveSpeakSelection(defaults: defaults)
        #expect(selection.provider == .openai)
        #expect(selection.model == "gpt-realtime-2.1-mini")
        #expect(selection.voice == "marin")
    }

    @Test("speak falls back to the provider's default voice for an invalid stored voice")
    func speakSelectionFallsBackForInvalidVoice() {
        let defaults = freshDefaults()
        defaults.set(TTSProviderKind.openai.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gpt-4o-mini-tts", forKey: SettingsKeys.ttsModel)
        defaults.set("not-a-real-voice", forKey: SettingsKeys.ttsVoice)

        let selection = MCPToolCatalog.resolveSpeakSelection(defaults: defaults)
        #expect(selection.provider == .openai)
        #expect(selection.voice == TTSCatalog.defaultVoice(for: .openai))
    }

    @Test("SettingsSnapshot exposes no key/token/secret-shaped fields")
    func settingsSnapshotHasNoSecretFields() {
        let forbidden = ["key", "token", "secret", "password", "credential"]
        for coding in SettingsSnapshot.CodingKeys.allCases {
            let name = coding.stringValue.lowercased()
            for word in forbidden {
                #expect(
                    name.contains(word) == false, "SettingsSnapshot field '\(coding.stringValue)' looks secret-shaped")
            }
        }
    }

    @Test("a recording added while a delete_recordings approval is parked is not swept into the delete")
    func frozenBatchExcludesRecordingAddedDuringApproval() {
        // The approval summary froze this "all"/query batch over the two recordings the user saw.
        let kept1 = UUID()
        let kept2 = UUID()
        let frozen: Set<UUID> = [kept1, kept2]
        // A dictation completed while the user was deciding, growing the list by one.
        let addedDuringApproval = UUID()
        let present: Set<UUID> = [kept1, kept2, addedDuringApproval]

        let doomed = MCPToolCatalog.frozenDeletionIDs(frozen: frozen, present: present)
        #expect(doomed == [kept1, kept2])
        #expect(doomed.contains(addedDuringApproval) == false)
    }

    @Test("a recording deleted during the approval window is dropped from the frozen batch (shrink-safe)")
    func frozenBatchSkipsRecordingRemovedDuringApproval() {
        let kept = UUID()
        let removedDuringApproval = UUID()
        let frozen: Set<UUID> = [kept, removedDuringApproval]
        let present: Set<UUID> = [kept]  // `removedDuringApproval` is already gone by run time

        let doomed = MCPToolCatalog.frozenDeletionIDs(frozen: frozen, present: present)
        #expect(doomed == [kept])
    }

    @Test("set_transcription honors an unlisted OpenRouter model id")
    func setTranscriptionHonorsOpenRouterModel() async throws {
        let defaults = freshDefaults()
        defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set(TranscriptionCatalog.defaultModel(for: .groq), forKey: SettingsKeys.sttModel)
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        let registry = MCPToolRegistry.live(
            appState: nil, requestApproval: { _ in .approved }, defaults: defaults)
        let requested = "provider/model-not-in-the-curated-roster"

        let result = try await registry.call(
            name: "set_transcription", args: ["provider": .string("openrouter"), "model": .string(requested)])
        #expect(result.isError != true)
        #expect(defaults.string(forKey: SettingsKeys.sttProvider) == STTProviderKind.openRouter.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.sttModel) == requested)
        let snapshot = SettingsSnapshot.current(defaults: defaults, activeTransformation: nil)
        #expect(snapshot.transcriptionModel == requested)
    }

    @Test("get_settings reports the custom model id for the custom STT provider")
    func settingsSnapshotCustomProviderReportsCustomModel() {
        let defaults = freshDefaults()
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("sttModel-should-not-be-reported", forKey: SettingsKeys.sttModel)
        defaults.set("my-custom-model", forKey: SettingsKeys.customModelID)

        let snapshot = SettingsSnapshot.current(defaults: defaults, activeTransformation: nil)
        #expect(snapshot.transcriptionModel == "my-custom-model")
    }

    @Test("get_settings reports the stt model for a catalog STT provider")
    func settingsSnapshotCatalogProviderReportsSttModel() {
        let defaults = freshDefaults()
        defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("whisper-large-v3-turbo", forKey: SettingsKeys.sttModel)
        defaults.set("ignored-custom-model", forKey: SettingsKeys.customModelID)

        let snapshot = SettingsSnapshot.current(defaults: defaults, activeTransformation: nil)
        #expect(snapshot.transcriptionModel == "whisper-large-v3-turbo")
    }

    @Test("get_settings resolves a custom TTS voice to its real id, not the sentinel")
    func settingsSnapshotResolvesCustomTTSVoice() {
        let defaults = freshDefaults()
        defaults.set(TTSProviderKind.elevenLabs.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(TTSCatalog.customVoiceSentinel, forKey: SettingsKeys.ttsVoice)
        defaults.set("real-voice-id-123", forKey: SettingsKeys.ttsCustomVoiceID)

        let snapshot = SettingsSnapshot.current(defaults: defaults, activeTransformation: nil)
        #expect(snapshot.ttsProvider == TTSProviderKind.elevenLabs.rawValue)
        #expect(snapshot.ttsVoice == "real-voice-id-123")
    }

    @Test("get_settings echoes the same TTS fallback speak uses for a stale voice")
    func settingsSnapshotResolvesStaleTTSVoiceToDefault() {
        let defaults = freshDefaults()
        defaults.set(TTSProviderKind.openai.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gpt-4o-mini-tts", forKey: SettingsKeys.ttsModel)
        defaults.set("not-a-real-voice", forKey: SettingsKeys.ttsVoice)

        let snapshot = SettingsSnapshot.current(defaults: defaults, activeTransformation: nil)
        let spoken = MCPToolCatalog.resolveSpeakSelection(defaults: defaults)
        #expect(snapshot.ttsVoice == spoken.voice)
        #expect(snapshot.ttsVoice == TTSCatalog.defaultVoice(for: .openai))
    }

    @Test("no MCP source references the token store outside MCPServerController")
    func mcpSourcesReferenceTokenStoreOnlyInController() throws {
        let mcpDir =
            URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // VikyVoiceTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("Sources/VikyVoice/MCP")

        let files = try FileManager.default.contentsOfDirectory(at: mcpDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.isEmpty == false, "no MCP sources found at \(mcpDir.path)")

        for file in files where file.lastPathComponent != "MCPServerController.swift" {
            let contents = try String(contentsOf: file, encoding: .utf8)
            #expect(
                contents.contains("Keychain") == false,
                "\(file.lastPathComponent) references Keychain outside MCPServerController")
            #expect(
                contents.contains("kSecValueData") == false,
                "\(file.lastPathComponent) references kSecValueData outside MCPServerController")
        }
    }

    // MARK: - The dictation route

    @Test("the dictation tools stay hidden until the pane toggle is on")
    func dictationGroupFollowsItsToggle() {
        let defaults = freshDefaults()
        let hidden = liveRegistry(defaults: defaults).listing(instructions: "").map(\.name)
        #expect(hidden.contains("claim_dictation") == false)
        #expect(hidden.contains("next_dictation") == false)
        #expect(hidden.contains("release_dictation") == false)

        defaults.set(true, forKey: SettingsKeys.mcpToolsDictation)
        let shown = liveRegistry(defaults: defaults).listing(instructions: "").map(\.name)
        #expect(shown.contains("claim_dictation"))
        #expect(shown.contains("next_dictation"))
        #expect(shown.contains("release_dictation"))
    }

    @Test("claim_dictation asks the user and release_dictation does not")
    func claimAsksAndReleaseDoesNot() async throws {
        let spy = ApprovalSpy()
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsDictation)
        // Its own router, never the singleton: a claim here must not travel to a sibling test, and
        // the summary must be the first-claim wording whatever else is running.
        let router = DictationRouter()
        let registry = MCPToolRegistry.live(
            appState: nil, requestApproval: { await spy.approve($0) }, defaults: defaults,
            router: router)

        let claimed = try await registry.call(name: "claim_dictation", args: [:])
        #expect(claimed.isError != true)
        #expect(spy.summaries.count == 1)
        #expect(spy.summaries.first?.contains("route your dictation") == true)
        #expect(router.isRouting)

        // Releasing only hands the user's dictation back — a prompt for that would mean a client
        // cannot hang up without the user present.
        let released = try await registry.call(name: "release_dictation", args: [:])
        #expect(released.isError != true)
        #expect(spy.summaries.count == 1)
        #expect(router.isRouting == false)
    }

    @Test("a routed take serializes with the same camelCase keys as every other tool result")
    func routedTakeUsesTheCatalogWireShape() throws {
        // The route carries the final text alone: a `transcript` or `transformedText` key reappearing
        // here, or a snake_case spelling, would change what the agent reads by name.
        let take = RoutedTake(id: UUID(), date: Date(), text: "Hello.", originApp: "TextEdit")
        let data = try JSONEncoder().encode(take)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object.keys.sorted() == ["date", "id", "originApp", "text"])
        // The date is ISO 8601 like `RecordingSummary`'s, not the encoder's default number.
        #expect(object["date"] is String)
        #expect(object["id"] as? String == take.id.uuidString)
    }

    @Test("a denied claim_dictation routes nothing")
    func deniedClaimRoutesNothing() async throws {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsDictation)
        let router = DictationRouter()
        // The denying hook stands in for a registry built without approval wiring.
        let registry = MCPToolRegistry.live(
            appState: nil, requestApproval: { _ in .denied }, defaults: defaults, router: router)
        let result = try await registry.call(name: "claim_dictation", args: [:])

        #expect(result.isError == true)
        #expect(router.isRouting == false)
    }

    @Test("an approval cannot claim the route after the Dictation group is disabled")
    func claimRechecksDictationGroupAfterApproval() async throws {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsDictation)
        let router = DictationRouter()
        defer { router.release(reason: .released) }
        let registry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { _ in
                defaults.set(false, forKey: SettingsKeys.mcpToolsDictation)
                return .approved
            },
            defaults: defaults, router: router)

        let result = try await registry.call(name: "claim_dictation", args: [:])

        #expect(result.isError == true)
        #expect(router.isRouting == false)
    }
}
