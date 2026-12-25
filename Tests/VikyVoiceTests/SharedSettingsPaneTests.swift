import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["VIKY_MS2A_UI"] == "1"),
    .serialized,
    .timeLimit(.minutes(2))
)
struct SharedSettingsPaneTests {
    private func pump() async {
        for _ in 0..<20 {
            spin()
            await Task.yield()
        }
    }

    private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

    @Test func sharedSettingsPreserveSelectionsAndExposeOnlySupportedControls() async throws {
        TestDataRoot.activate()
        let suite = "shared-settings-ui-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        let backend = InMemoryKeychain()
        let textModels = LocalTextModelStore(
            root: fixture.directory.appending(path: "text"),
            transfer: { _, _, _ in throw CancellationError() }
        )
        await textModels.whenScanned()
        let model = LocalTextModelCatalog.qwen3Instruct
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 680, height: 2400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }
        @MainActor func show<V: View>(_ view: V, _ name: String) async throws {
            hosting.rootView = AnyView(
                view
                    .id(name)
                    .defaultAppStorage(defaults)
                    .environment(\.localTextModelStore, textModels)
                    .themed(.prism, colorScheme: .dark)
                    .padding(18)
                    .frame(width: 680, height: 2400, alignment: .top)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.14))
            )
            await pump()
            hosting.layoutSubtreeIfNeeded()
            if let directory = ProcessInfo.processInfo.environment["VIKY_RENDER_DIR"] {
                let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                let data = try #require(rep.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: directory).appending(path: "ms2a-\(name).png"))
            }
        }
        defaults.set("Ana, ACME", forKey: SettingsKeys.sttVocabulary)
        defaults.set("ACME, Bohdan", forKey: SettingsKeys.meetingVocabulary)
        defaults.set("iOS engineer", forKey: SettingsKeys.sttContextPrompt)
        try await show(PersonalizationSettingsView(defaults: defaults), "personalization")
        #expect(VocabularyTerms.parse(SharedVocabulary.read(in: defaults)) == ["Ana", "ACME", "Bohdan"])
        if ProcessInfo.processInfo.environment["VIKY_MS2A_RENDER_CORRECTION"] == "1" {
            hosting.rootView = AnyView(EmptyView())
            await pump()
            defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.sttProvider)
            defaults.set("http://localhost:9999/v1", forKey: SettingsKeys.customBaseURL)
            defaults.set("my-acoustic-model", forKey: SettingsKeys.customModelID)
            try await show(
                TranscriptionSettingsView(appState: appState, keychainBackend: backend, selectionDefaults: defaults),
                "transcription-custom"
            )
            #expect(defaults.string(forKey: SettingsKeys.customModelID) == "my-acoustic-model")
            #expect(defaults.string(forKey: SettingsKeys.customBaseURL) == "http://localhost:9999/v1")
            return
        }
        for provider in [STTProviderKind.local, .groq, .custom, .openRouter] {
            hosting.rootView = AnyView(EmptyView())
            await pump()
            defaults.set(provider.rawValue, forKey: SettingsKeys.sttProvider)
            let id =
                provider == .local
                ? LocalModelStore.defaultModelID : provider == .openRouter ? "operator/custom-stt" : "whisper-large-v3"
            defaults.set(id, forKey: SettingsKeys.sttModel)
            defaults.set("http://localhost:9999/v1", forKey: SettingsKeys.customBaseURL)
            defaults.set("my-acoustic-model", forKey: SettingsKeys.customModelID)
            try await show(
                TranscriptionSettingsView(appState: appState, keychainBackend: backend, selectionDefaults: defaults),
                "transcription-\(provider.rawValue)"
            )
            #expect(defaults.string(forKey: SettingsKeys.sttModel) == id)
            #expect(defaults.string(forKey: SettingsKeys.customModelID) == "my-acoustic-model")
        }
        defaults.set(MeetingProviderKind.localParakeet.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(TransformProviderKind.groq.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
        defaults.set("operator/custom-cleanup", forKey: SettingsKeys.meetingCleanupModel)
        defaults.set(false, forKey: SettingsKeys.meetingCleanupEnabled)
        defaults.set(false, forKey: SettingsKeys.meetingSummaryEnabled)
        let meetings = MeetingsSettingsView(appState: appState, keychainBackend: backend)
        try await show(meetings, "meetings-off")
        let cleanup = try #require(
            AccessibilityTestSupport.find(in: hosting, label: "Correct names and punctuation", role: .checkBox)
        )
        #expect(AccessibilityTestSupport.press(cleanup, in: window))
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingCleanupEnabled))
        #expect(defaults.string(forKey: SettingsKeys.meetingCleanupModel) == "operator/custom-cleanup")
        try await show(meetings, "meetings-cloud-cleanup")
        let enabledCleanup = try #require(
            AccessibilityTestSupport.find(in: hosting, label: "Correct names and punctuation", role: .checkBox)
        )
        #expect(AccessibilityTestSupport.press(enabledCleanup, in: window))
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingCleanupEnabled) == false)
        #expect(defaults.string(forKey: SettingsKeys.meetingCleanupModel) == "operator/custom-cleanup")
        hosting.rootView = AnyView(EmptyView())
        await pump()
        defaults.set(TransformProviderKind.local.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
        defaults.set(model.id, forKey: SettingsKeys.meetingCleanupModel)
        defaults.set(true, forKey: SettingsKeys.meetingCleanupEnabled)
        defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
        try await show(meetings, "meetings-local-text")
        for provider in [TransformProviderKind.local, .openai] {
            let preset = TransformationPreset(
                id: UUID(),
                name: "Keep meaning",
                provider: provider,
                model: provider == .local ? model.id : "operator/custom-chat",
                systemPrompt: "Keep names and numbers unchanged."
            )
            try await show(
                TransformationEditorView(
                    title: "Edit transformation",
                    keychainBackend: backend,
                    preset: preset,
                    onSave: { _ in }
                ),
                "transformation-\(provider.rawValue)"
            )
        }
        try await show(
            SettingsCard("Download states") {
                ModelDownloadRow(
                    title: "Missing",
                    isDownloaded: false,
                    progress: nil,
                    errorMessage: nil,
                    onDownload: {},
                    onDelete: {}
                ) { Text("Synthetic model state") }
                RowDivider()
                ModelDownloadRow(
                    title: "Downloading",
                    isDownloaded: false,
                    progress: 0.42,
                    errorMessage: nil,
                    onDownload: {},
                    onDelete: {},
                    onCancel: {}
                ) { Text("Synthetic model state") }
                RowDivider()
                ModelDownloadRow(
                    title: "Downloaded",
                    isDownloaded: true,
                    progress: nil,
                    errorMessage: nil,
                    onDownload: {},
                    onDelete: {}
                ) { Text("Synthetic model state") }
            },
            "download-states"
        )
        #expect(backend.calls.allSatisfy { $0.hasPrefix("read ") })
    }
}
