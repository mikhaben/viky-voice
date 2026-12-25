import AppKit
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VIKY_MS2B_UI"] == "1"), .serialized, .timeLimit(.minutes(1)))
struct MeetingTextSettingsPaneTests {
    private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    private func pump() async {
        for _ in 0..<25 {
            spin()
            await Task.yield()
        }
    }

    @Test func capturedSummaryControlsAndIndependentProcessingStatuses() async throws {
        TestDataRoot.activate()
        let suite = "meeting-text-ui-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        let backend = InMemoryKeychain()
        let models = LocalTextModelStore(
            root: fixture.directory.appending(path: "text"),
            transfer: { _, _, _ in throw CancellationError() }
        )
        await models.whenScanned()
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 680, height: 2600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }
        @MainActor func show<V: View>(_ view: V, _ name: String) async throws {
            host.rootView = AnyView(
                view
                    .id(name)
                    .defaultAppStorage(defaults)
                    .environment(\.localTextModelStore, models)
                    .themed(.prism, colorScheme: .dark)
                    .padding(18)
                    .frame(width: 680, height: 2600, alignment: .top)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.14))
            )
            await pump()
            host.layoutSubtreeIfNeeded()
            if let directory = ProcessInfo.processInfo.environment["VIKY_RENDER_DIR"] {
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: directory).appending(path: "ms2b-\(name).png")
                )
            }
        }
        for key in [
            SettingsKeys.meetingStartMuted, SettingsKeys.meetingWarnSpeakerPickup,
            SettingsKeys.meetingPreferLocalRetry, SettingsKeys.meetingLiveWindow, SettingsKeys.meetingCleanupEnabled,
            SettingsKeys.meetingSpeakerMemory, SettingsKeys.meetingAutoDetect, SettingsKeys.meetingAutoStopAsk,
        ] {
            defaults.set(false, forKey: key)
        }
        defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
        defaults.set(TransformProviderKind.openai.rawValue, forKey: SettingsKeys.meetingSummaryProvider)
        defaults.set("operator/custom-summary", forKey: SettingsKeys.meetingSummaryModel)
        let pane = MeetingsSettingsView(appState: appState, keychainBackend: backend)
        try await show(pane, "cloud-summary")
        let allToggles = AccessibilityTestSupport.toggles(in: host)
        #expect(allToggles.count == 9)
        let enabled = allToggles.filter { AccessibilityTestSupport.isToggleOn($0) }
        try #require(enabled.count == 1)
        let summary = try #require(
            AccessibilityTestSupport.find(in: host, identifier: SettingsKeys.meetingSummaryEnabled)
                ?? AccessibilityTestSupport.find(in: host, label: "Summarize meetings", role: .button)
        )
        #expect(AccessibilityTestSupport.isToggleOn(summary))
        #expect(AccessibilityTestSupport.press(summary, in: window))
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled) == false)
        try await show(pane, "summary-off")
        #expect(defaults.string(forKey: SettingsKeys.meetingSummaryModel) == "operator/custom-summary")
        #expect(defaults.string(forKey: SettingsKeys.meetingSummaryProvider) == TransformProviderKind.openai.rawValue)
        let reloaded = try #require(
            AccessibilityTestSupport.find(in: host, identifier: SettingsKeys.meetingSummaryEnabled)
                ?? AccessibilityTestSupport.find(in: host, label: "Summarize meetings", role: .button)
        )
        #expect(AccessibilityTestSupport.isToggleOn(reloaded) == false)
        #expect(AccessibilityTestSupport.press(reloaded, in: window))
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled))
        #expect(defaults.string(forKey: SettingsKeys.meetingSummaryModel) == "operator/custom-summary")
        host.rootView = AnyView(EmptyView())
        await pump()
        defaults.set(TransformProviderKind.local.rawValue, forKey: SettingsKeys.meetingSummaryProvider)
        defaults.set(LocalTextModelCatalog.qwen3Instruct.id, forKey: SettingsKeys.meetingSummaryModel)
        try await show(pane, "local-summary")
        let store = MeetingStore(rootURL: fixture.directory.appending(path: "Meetings"))
        var failed = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        failed.state = .completed
        failed.primaryTranscriptionComplete = true
        failed.enhancement = .awaitingModels
        failed.cleanupResolution = .failed(
            sourceHash: "fixture",
            message: "Cleanup provider failed. Original transcript was kept."
        )
        failed.enhancementErrorMessage = "Available audio is waiting for speaker models."
        var incomplete = failed
        incomplete.state = .partial
        incomplete.primaryTranscriptionComplete = false
        incomplete.hasRecoveryAudio = true
        incomplete.cleanupResolution = nil
        incomplete.enhancement = .unsupported
        incomplete.enhancementErrorMessage = "Speaker labels are incomplete: some speech has no retained audio."
        try await show(
            VStack(alignment: .leading, spacing: 18) {
                MeetingProcessingStatusView(entry: failed, coordinator: nil)
                MeetingProcessingStatusView(entry: incomplete, coordinator: nil)
                MeetingSummaryView(
                    display: .ready(text: "Ana will send the invoice tomorrow."),
                    onRetry: {},
                    provider: .openai
                )
                MeetingSummaryView(display: .stale, onRetry: {}, provider: .openai)
                MeetingSummaryView(
                    display: .failed(message: "OpenAI API key is missing. No Local fallback was attempted."),
                    onRetry: {},
                    provider: .openai
                )
            },
            "processing-statuses"
        )
        #expect(backend.calls.allSatisfy { $0.hasPrefix("read ") })
    }
}
