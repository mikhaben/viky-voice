import AppKit
import Foundation
import MCP
import SwiftUI
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
private final class SettingsApprovalSpy {
    var summaries: [String] = []
    var outcome: MCPApprovalOutcome = .approved

    func approve(_ summary: String) async -> MCPApprovalOutcome {
        summaries.append(summary)
        return outcome
    }
}

private func textOutput(_ result: CallTool.Result) -> String {
    for item in result.content {
        if case .text(let text, _, _) = item { return text }
    }
    return ""
}

private func decodeOutput<T: Decodable>(_ type: T.Type, from result: CallTool.Result) throws -> T {
    try JSONDecoder().decode(type, from: Data(textOutput(result).utf8))
}

@MainActor
@Suite("MCP settings and transform tools", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct MCPSettingsAndTransformToolsTests {
    private static let newSettingsTools = [
        "list_models",
        "list_voices",
        "set_voice",
        "set_appearance",
        "add_vocabulary",
        "remove_vocabulary",
    ]

    private func freshDefaults(settings: Bool = false, transformations: Bool = false) throws -> UserDefaults {
        let suite = "mcp-settings-tools-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        if settings { defaults.set(true, forKey: SettingsKeys.mcpToolsSettings) }
        if transformations { defaults.set(true, forKey: SettingsKeys.mcpToolsTransformations) }
        return defaults
    }

    @Test("group toggles hide and refuse every new settings tool and transform_text")
    func groupOffHidesAndRefusesNewTools() async throws {
        let defaults = try freshDefaults(settings: false, transformations: false)
        let registry = MCPToolRegistry.live(appState: nil, requestApproval: { _ in .approved }, defaults: defaults)
        let listed = Set(registry.listing(instructions: "").map(\.name))

        for name in Self.newSettingsTools + ["transform_text"] {
            #expect(listed.contains(name) == false)
            await #expect(throws: MCPError.self) {
                _ = try await registry.call(name: name, args: [:])
            }
        }
    }

    @Test("get_settings returns appearance, voice, and meeting choices alongside existing fields")
    func getSettingsReturnsExpandedChoices() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await fixture.store.whenLoaded()
        let defaults = try freshDefaults(settings: true)
        defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(ThemeColors.lagoon.rawValue, forKey: SettingsKeys.prismColors)
        defaults.set(AppearanceMode.dark.rawValue, forKey: SettingsKeys.appearanceMode)
        defaults.set(WidgetStyle.voiceBars.rawValue, forKey: SettingsKeys.widgetStyle)
        defaults.set("Speak slowly", forKey: SettingsKeys.ttsVoiceInstructions)
        defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
        defaults.set(true, forKey: SettingsKeys.meetingStartMuted)

        let registry = MCPToolRegistry.live(appState: appState, requestApproval: { _ in .denied }, defaults: defaults)
        let res = try await registry.call(name: "get_settings", args: [:])
        #expect(res.isError != true)
        let snap = try decodeOutput(SettingsSnapshot.self, from: res)
        #expect(snap.appearance.theme == "prism")
        #expect(snap.appearance.colors == "lagoon")
        #expect(snap.appearance.mode == "dark")
        #expect(snap.appearance.widgetStyle == "voice_bars")
        #expect(snap.ttsVoiceInstructions == "Speak slowly")
        #expect(snap.meetings.summaryEnabled == true)
        #expect(snap.meetings.startMuted == true)
    }

    @Test("list_models reports providers with keys or local availability and never leaks any key or token")
    func listModelsReportsAvailabilityWithoutLeakingSecrets() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await fixture.store.whenLoaded()
        let defaults = try freshDefaults(settings: true)
        defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("whisper-large-v3-turbo", forKey: SettingsKeys.sttModel)
        let backend = InMemoryKeychain()
        let plantedSecrets = [
            "fixture-groq-value-9876",
            "fixture-anthropic-value-4321",
            "fixture-openai-value-1111",
            "fixture-mcp-bearer-5555",
        ]

        try await Keychain.$backend.withValue(backend) {
            #expect(Keychain.set(plantedSecrets[0], account: KeychainAccounts.groq))
            #expect(Keychain.set(plantedSecrets[1], account: KeychainAccounts.anthropic))
            #expect(Keychain.set(plantedSecrets[2], account: KeychainAccounts.openai))
            #expect(Keychain.set(plantedSecrets[3], account: KeychainAccounts.mcp))

            let registry = MCPToolRegistry.live(
                appState: appState, requestApproval: { _ in .approved }, defaults: defaults)

            let allRes = try await registry.call(name: "list_models", args: [:])
            #expect(allRes.isError != true)
            let raw = textOutput(allRes)
            for secret in plantedSecrets {
                #expect(raw.contains(secret) == false)
            }

            let catalog = try decodeOutput(ModelsCatalogResult.self, from: allRes)
            let stt = try #require(catalog.transcription)
            #expect(stt.currentProvider == "groq")
            #expect(stt.providers.contains { $0.provider == "groq" && $0.hasKey && $0.isCurrent })
            #expect(stt.providers.contains { $0.provider == "openai" && $0.hasKey })
            #expect(stt.providers.contains { $0.provider == "fireworks" } == false)

            let transform = try #require(catalog.transformations)
            #expect(transform.providers.contains { $0.provider == "anthropic" && $0.hasKey })
            #expect(transform.providers.contains { $0.provider == "mistral" } == false)

            let speech = try #require(catalog.speech)
            #expect(speech.providers.contains { $0.provider == "system" && $0.isLocal && !$0.hasKey })
            #expect(speech.providers.contains { $0.provider == "openai" && $0.hasKey })
            #expect(speech.providers.contains { $0.provider == "xai" } == false)

            let speechOnlyRes = try await registry.call(name: "list_models", args: ["category": "speech"])
            let speechOnly = try decodeOutput(ModelsCatalogResult.self, from: speechOnlyRes)
            #expect(speechOnly.transcription == nil)
            #expect(speechOnly.transformations == nil)
            #expect(speechOnly.speech != nil)

            let badCategory = try await registry.call(name: "list_models", args: ["category": "video"])
            #expect(badCategory.isError == true)

            let extraChecks: [CallTool.Result] = [
                try await registry.call(name: "get_settings", args: [:]),
                try await registry.call(name: "list_voices", args: ["provider": "openai"]),
                try await registry.call(name: "set_voice", args: ["provider": "openai", "voice": "marin"]),
                try await registry.call(name: "set_appearance", args: ["theme": "folio", "mode": "light"]),
                try await registry.call(name: "add_vocabulary", args: ["term": "GraphQL"]),
                try await registry.call(name: "remove_vocabulary", args: ["term": "GraphQL"]),
            ]
            for checkResult in extraChecks {
                let text = textOutput(checkResult)
                for secret in plantedSecrets {
                    #expect(text.contains(secret) == false)
                }
            }
        }
    }

    @Test("list_voices and set_voice validate atomically, respect approval, and work when locked")
    func listAndSetVoiceValidationAndApproval() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await fixture.store.whenLoaded()
        let defaults = try freshDefaults(settings: true)
        let spy = SettingsApprovalSpy()
        let registry = MCPToolRegistry.live(
            appState: appState, requestApproval: { await spy.approve($0) }, defaults: defaults)

        let voicesRes = try await registry.call(name: "list_voices", args: ["provider": "openai"])
        #expect(voicesRes.isError != true)
        let voices = try decodeOutput(VoiceListResult.self, from: voicesRes)
        #expect(voices.provider == "openai")
        #expect(voices.voices.contains { $0.id == "marin" })

        let badProviderVoices = try await registry.call(name: "list_voices", args: ["provider": "nope"])
        #expect(badProviderVoices.isError == true)

        let badAtomic = try await registry.call(
            name: "set_voice", args: ["provider": "openai", "voice": "not-a-real-openai-voice"])
        #expect(badAtomic.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.ttsProvider) == nil)

        spy.outcome = .denied
        let denied = try await registry.call(
            name: "set_voice", args: ["provider": "openai", "voice": "marin"])
        #expect(denied.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.ttsProvider) == nil)

        spy.outcome = .approved
        let setRes = try await registry.call(
            name: "set_voice",
            args: ["provider": "openai", "model": "gpt-realtime-2.1-mini", "voice": "marin", "instructions": "Warm"])
        #expect(setRes.isError != true)
        let snap = try decodeOutput(SettingsSnapshot.self, from: setRes)
        #expect(snap.ttsProvider == "openai")
        #expect(snap.ttsModel == "gpt-realtime-2.1-mini")
        #expect(snap.ttsVoice == "marin")
        #expect(snap.ttsVoiceInstructions == "Warm")
        #expect(defaults.string(forKey: SettingsKeys.ttsVoice) == "marin")
    }

    @Test("set_appearance validates theme/colors/mode/widget_style atomically and triggers live refresh")
    func setAppearanceValidatesAndApplies() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await fixture.store.whenLoaded()
        let defaults = try freshDefaults(settings: true)
        let spy = SettingsApprovalSpy()
        var appliedCalls: [(AppearanceMode?, Bool)] = []
        let registry = MCPToolRegistry.live(
            appState: appState,
            requestApproval: { await spy.approve($0) },
            defaults: defaults,
            applyAppearance: { mode, styleChanged in
                appliedCalls.append((mode, styleChanged))
            })

        let mismatch = try await registry.call(
            name: "set_appearance", args: ["theme": "folio", "colors": "dusk"])
        #expect(mismatch.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.appTheme) == nil)
        #expect(appliedCalls.isEmpty)

        let badStyle = try await registry.call(
            name: "set_appearance", args: ["theme": "prism", "widget_style": "sparkles"])
        #expect(badStyle.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.appTheme) == nil)
        #expect(appliedCalls.isEmpty)

        spy.outcome = .denied
        let denied = try await registry.call(name: "set_appearance", args: ["mode": "dark"])
        #expect(denied.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.appearanceMode) == nil)

        spy.outcome = .approved
        let ok = try await registry.call(
            name: "set_appearance",
            args: ["theme": "prism", "colors": "lagoon", "mode": "dark", "widget_style": "voice_wave"])
        #expect(ok.isError != true)
        let snap = try decodeOutput(SettingsSnapshot.self, from: ok)
        #expect(snap.appearance.theme == "prism")
        #expect(snap.appearance.colors == "lagoon")
        #expect(snap.appearance.mode == "dark")
        #expect(snap.appearance.widgetStyle == "voice_wave")
        #expect(defaults.string(forKey: SettingsKeys.widgetStyle) == WidgetStyle.voiceWave.rawValue)
        #expect(appliedCalls.count == 1)
        #expect(appliedCalls[0].0 == .dark)
        #expect(appliedCalls[0].1 == true)
    }

    @Test("add_vocabulary and remove_vocabulary manage single terms, reject bad input, and respect approval")
    func vocabularySingleTermTools() async throws {
        let defaults = try freshDefaults(settings: true)
        let spy = SettingsApprovalSpy()
        let registry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { await spy.approve($0) },
            defaults: defaults)

        let badComma = try await registry.call(name: "add_vocabulary", args: ["term": "one, two"])
        #expect(badComma.isError == true)
        #expect(SharedVocabulary.read(in: defaults).isEmpty)

        let badEmpty = try await registry.call(name: "add_vocabulary", args: ["term": "   "])
        #expect(badEmpty.isError == true)

        spy.outcome = .denied
        let deniedAdd = try await registry.call(name: "add_vocabulary", args: ["term": "Kubernetes"])
        #expect(deniedAdd.isError == true)
        #expect(SharedVocabulary.read(in: defaults).isEmpty)

        spy.outcome = .approved
        let addedRes = try await registry.call(name: "add_vocabulary", args: ["term": "Kubernetes"])
        let added = try decodeOutput(VocabularyChangeResult.self, from: addedRes)
        #expect(added.status == "added")
        #expect(added.terms == ["Kubernetes"])

        let duplicateRes = try await registry.call(name: "add_vocabulary", args: ["term": "kubernetes"])
        let duplicate = try decodeOutput(VocabularyChangeResult.self, from: duplicateRes)
        #expect(duplicate.status == "already_present")
        #expect(duplicate.terms == ["Kubernetes"])

        _ = try await registry.call(name: "add_vocabulary", args: ["term": "gRPC"])

        let missingRemove = try await registry.call(name: "remove_vocabulary", args: ["term": "UnknownTerm"])
        #expect(missingRemove.isError == true)
        #expect(VocabularyTerms.parse(SharedVocabulary.read(in: defaults)) == ["Kubernetes", "gRPC"])

        spy.outcome = .denied
        let deniedRemove = try await registry.call(name: "remove_vocabulary", args: ["term": "Kubernetes"])
        #expect(deniedRemove.isError == true)
        #expect(VocabularyTerms.parse(SharedVocabulary.read(in: defaults)) == ["Kubernetes", "gRPC"])

        spy.outcome = .approved
        let removedRes = try await registry.call(name: "remove_vocabulary", args: ["term": "kubernetes"])
        let removed = try decodeOutput(VocabularyChangeResult.self, from: removedRes)
        #expect(removed.status == "removed")
        #expect(removed.terms == ["gRPC"])
    }

    @Test(
        "transform_text runs chosen or active preset without saving or pasting and enforces approval")
    func transformTextRunsCleanlyAndEnforcesGates() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let calls = Mutex<[(TransformProviderKind, String, String, String)]>([])
        let appState = AppState(
            runTransformation: { provider, model, prompt, text in
                calls.withLock { $0.append((provider, model, prompt, text)) }
                return "CLEAN: \(text.uppercased())"
            },
            store: fixture.store)
        await fixture.store.whenLoaded()

        let presetA = TransformationPreset(
            id: UUID(), name: "Clean Prose", provider: .groq, model: "openai/gpt-oss-120b",
            systemPrompt: "Fix grammar.")
        let presetB = TransformationPreset(
            id: UUID(), name: "Bullets", provider: .openai, model: "gpt-6.2-sol",
            systemPrompt: "Make bullets.")
        fixture.store.addTransformation(presetA)
        fixture.store.addTransformation(presetB)
        fixture.store.activeTransformationID = presetA.id

        let defaults = try freshDefaults(transformations: true)
        let spy = SettingsApprovalSpy()
        let registry = MCPToolRegistry.live(
            appState: appState, requestApproval: { await spy.approve($0) }, defaults: defaults)

        let badEmpty = try await registry.call(name: "transform_text", args: ["text": "  "])
        #expect(badEmpty.isError == true)
        #expect(calls.withLock { $0.isEmpty })

        let badPreset = try await registry.call(
            name: "transform_text", args: ["text": "hello", "id_or_name": "Missing Preset"])
        #expect(badPreset.isError == true)
        #expect(calls.withLock { $0.isEmpty })

        spy.outcome = .denied
        let denied = try await registry.call(name: "transform_text", args: ["text": "hello"])
        #expect(denied.isError == true)
        #expect(calls.withLock { $0.isEmpty })

        spy.outcome = .approved
        let activeRes = try await registry.call(name: "transform_text", args: ["text": "hello world"])
        #expect(activeRes.isError != true)
        let activeOut = try decodeOutput(TransformTextResult.self, from: activeRes)
        #expect(activeOut.presetId == presetA.id.uuidString)
        #expect(activeOut.text == "CLEAN: HELLO WORLD")
        #expect(fixture.store.recordings.isEmpty)

        let chosenRes = try await registry.call(
            name: "transform_text", args: ["text": "one two", "id_or_name": "Bullets"])
        #expect(chosenRes.isError != true)
        let chosenOut = try decodeOutput(TransformTextResult.self, from: chosenRes)
        #expect(chosenOut.presetId == presetB.id.uuidString)
        #expect(chosenOut.provider == "openai")
        #expect(chosenOut.text == "CLEAN: ONE TWO")
        #expect(fixture.store.recordings.isEmpty)
    }

    @Test("renders MCPSettingsView offscreen in Folio light and Prism dark when VIKY_MCP_SNAPSHOTS is set")
    func renderMCPSettingsSnapshots() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["VIKY_MCP_SNAPSHOTS"], !outputDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let looks: [(slug: String, theme: Theme, scheme: ColorScheme, appearance: NSAppearance.Name, backdrop: Color)] =
            [
                (
                    "folio-light", .folio, .light, .aqua,
                    Color(red: 0.894, green: 0.875, blue: 0.886)
                ),
                (
                    "prism-dark", .prism, .dark, .darkAqua,
                    Color(red: 0.16, green: 0.19, blue: 0.30)
                ),
            ]

        for look in looks {
            let suite = "mcp-snap-\(look.slug)-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(look.theme.id.rawValue, forKey: SettingsKeys.appTheme)
            defaults.set(true, forKey: SettingsKeys.mcpServerEnabled)
            defaults.set(52737, forKey: SettingsKeys.mcpServerPort)
            defaults.set(true, forKey: SettingsKeys.mcpRequireAuth)

            let view = ZStack {
                look.backdrop
                MCPSnapshotPage {
                    MCPSettingsView(
                        defaults: defaults,
                        statusOverride: .running(port: 52737),
                        tokenOverride: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab1000")
                }
                .themed(look.theme, colorScheme: look.scheme)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            let size = NSSize(width: 720, height: 1360)
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            hosting.appearance = NSAppearance(named: look.appearance)
            let window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: look.appearance)
            window.contentView = hosting
            window.orderFrontImperceptibly()
            defer { window.close() }

            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            spinMainRunLoop(0.08)
            hosting.layoutSubtreeIfNeeded()
            CATransaction.flush()

            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: dirURL.appending(path: "\(look.slug)-mcp.png"))
        }
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

private struct MCPSnapshotPage<Content: View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: theme.metrics.sectionGap) {
                HStack {
                    Text("MCP Server")
                        .textRole(.windowTitle)
                        .foregroundStyle(.ink(.heading))
                    Spacer()
                    IconButton(
                        systemName: "xmark",
                        accessibilityLabel: "Close",
                        filled: true,
                        size: theme.metrics.closeButtonSize
                    ) {}
                }
                content()
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { Surface(kind: .page) }
        .overlay {
            if theme.id == .folio {
                PaperGrainOverlay()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
