import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["VIKY_LOCAL_TEXT_COLD_CHECK"] == "1"),
    .serialized,
    .timeLimit(.minutes(1))
)
struct MeetingSummaryToggleTests {
    private func pump() async {
        for _ in 0..<20 {
            spin()
            await Task.yield()
        }
    }

    private func spin() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    @Test func summaryToggleDoesNotInitializeNativeBackend() async throws {
        TestDataRoot.activate()
        let primed = ProcessInfo.processInfo.environment["VIKY_TOGGLE_PRIMED"] == "1"
        let root = TestDataRoot.url.appending(path: "cold-toggle-\(UUID().uuidString)")
        let suite = root.appending(path: "defaults").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(MeetingProviderKind.localParakeet.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(
            (primed ? TransformProviderKind.local : .groq).rawValue,
            forKey: SettingsKeys.meetingCleanupProvider
        )
        defaults.set(LocalTextModelCatalog.qwen3Instruct.id, forKey: SettingsKeys.meetingCleanupModel)
        defaults.set(primed, forKey: SettingsKeys.meetingCleanupEnabled)
        defaults.set(false, forKey: SettingsKeys.meetingSummaryEnabled)
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        let baseline = LocalTextRuntime.backendInitializationCount
        let hosting = NSHostingView(
            rootView: AnyView(
                MeetingsSettingsView(appState: appState, keychainBackend: InMemoryKeychain())
                    .defaultAppStorage(defaults)
                    .themed(.prism, colorScheme: .dark)
                    .frame(width: 640, height: 2400)
            )
        )
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 640, height: 2400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }
        await pump()
        if primed {
            defaults.set(TransformProviderKind.groq.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
            await pump()
        }
        let toggle = try #require(
            AccessibilityTestSupport.find(in: hosting, identifier: SettingsKeys.meetingSummaryEnabled)
                ?? AccessibilityTestSupport.find(in: hosting, label: "Summarize meetings", role: .button)
        )
        #expect(AccessibilityTestSupport.press(toggle, in: window))
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled))
        #expect(AccessibilityTestSupport.press(toggle, in: window))
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled) == false)
        #expect(AccessibilityTestSupport.press(toggle, in: window))
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled))
        #expect(LocalTextRuntime.backendInitializationCount == baseline)
    }
}
