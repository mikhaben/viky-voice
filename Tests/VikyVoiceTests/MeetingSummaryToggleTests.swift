import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["VIKY_LOCAL_TEXT_COLD_CHECK"] == "1"),
    .serialized, .timeLimit(.minutes(1)))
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

    private func switches(in view: NSView) -> [NSSwitch] {
        (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap { switches(in: $0) }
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
            (primed ? TransformProviderKind.local : .groq).rawValue, forKey: SettingsKeys.meetingCleanupProvider)
        defaults.set(LocalTextModelCatalog.qwen3Instruct.id, forKey: SettingsKeys.meetingCleanupModel)
        defaults.set(primed, forKey: SettingsKeys.meetingCleanupEnabled)
        defaults.set(false, forKey: SettingsKeys.meetingSummaryEnabled)
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        let baseline = LocalTextRuntime.backendInitializationCount
        print("TOGGLE pid=\(ProcessInfo.processInfo.processIdentifier) primed=\(primed) before-pane count=\(baseline)")
        let paneStart = ContinuousClock.now
        let hosting = NSHostingView(
            rootView: AnyView(
                MeetingsSettingsView(appState: appState, keychainBackend: InMemoryKeychain())
                    .defaultAppStorage(defaults)
                    .frame(width: 640, height: 1300)))
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 640, height: 1300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontRegardless()
        defer { window.close() }
        await pump()
        print(
            "TOGGLE pane-ms=\(paneStart.duration(to: .now).milliseconds) count=\(LocalTextRuntime.backendInitializationCount)"
        )
        if primed {
            defaults.set(TransformProviderKind.groq.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
            await pump()
        }
        let controls = switches(in: hosting)
        print("TOGGLE switches=\(controls.count)")
        let toggle = try #require(controls.count >= 3 ? controls[2] : nil)
        let started = ContinuousClock.now
        toggle.performClick(nil)
        await pump()
        print(
            "TOGGLE cold-ms=\(started.duration(to: .now).milliseconds) enabled=\(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled)) count=\(LocalTextRuntime.backendInitializationCount) main=\(LocalTextRuntime.backendInitializedOnMainThread)"
        )
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled))
        toggle.performClick(nil)
        await pump()
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled) == false)
        let warm = ContinuousClock.now
        toggle.performClick(nil)
        await pump()
        print(
            "TOGGLE warm-ms=\(warm.duration(to: .now).milliseconds) count=\(LocalTextRuntime.backendInitializationCount)"
        )
        #expect(defaults.bool(forKey: SettingsKeys.meetingSummaryEnabled))
        #expect(LocalTextRuntime.backendInitializationCount == baseline)
    }
}
