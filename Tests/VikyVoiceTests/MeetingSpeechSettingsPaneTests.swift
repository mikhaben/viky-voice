import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VIKY_PHASE3_UI"] == "1"), .serialized, .timeLimit(.minutes(1)))
struct MeetingSpeechSettingsPaneTests {
    private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    private func pump() async {
        for _ in 0..<30 {
            spin()
            await Task.yield()
        }
    }
    private func click(_ point: NSPoint, in view: NSView, window: NSWindow) async throws {
        let local = NSPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
        let location = view.convert(local, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        await pump()
    }

    @Test func normalSpeechControlsKeepLegacyAndCustomSelectionsAndExposeDeferredTiming() async throws {
        TestDataRoot.activate()
        let name = "meeting-speech-ui-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let backend = InMemoryKeychain()
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 680, height: 1750), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        @MainActor func show(_ tag: String) async throws {
            host.rootView = AnyView(
                SettingsPane { MeetingSpeechSettingsRows(keychainBackend: backend) }
                    .id(tag).defaultAppStorage(defaults).environment(\.colorScheme, .dark)
                    .padding(18).frame(width: 680, height: 1750, alignment: .top)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.14)))
            await pump()
            host.layoutSubtreeIfNeeded()
            if let directory = ProcessInfo.processInfo.environment["VIKY_RENDER_DIR"] {
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: directory).appending(path: "phase3-\(tag).png"))
            }
        }
        defaults.set(MeetingProviderKind.localParakeet.rawValue, forKey: SettingsKeys.meetingProvider)
        try await show("legacy-local-live")
        #expect(defaults.string(forKey: SettingsKeys.meetingProvider) == MeetingProviderKind.localParakeet.rawValue)
        try await click(NSPoint(x: 606, y: 65), in: host, window: window)
        let popover = try #require(
            NSApplication.shared.windows.first { $0 !== window && $0.isVisible && $0.frame.width < 500 })
        let content = try #require(popover.contentView)
        try await click(NSPoint(x: 70, y: 79), in: content, window: popover)
        #expect(defaults.string(forKey: SettingsKeys.meetingProvider) == STTProviderKind.openai.rawValue)
        try await show("openai-after-stop")
        host.rootView = AnyView(EmptyView())
        await pump()
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set("http://127.0.0.1:9999/v1", forKey: SettingsKeys.meetingCustomBaseURL)
        defaults.set("operator/custom-asr", forKey: SettingsKeys.meetingCustomModelID)
        try await show("custom-after-stop")
        #expect(defaults.string(forKey: SettingsKeys.meetingCustomModelID) == "operator/custom-asr")
        host.rootView = AnyView(EmptyView())
        await pump()
        defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(LocalModelClassification.cohereModelID, forKey: SettingsKeys.meetingModel)
        defaults.set(LanguageHint.auto.rawValue, forKey: SettingsKeys.languageHint)
        try await show("cohere-after-stop")
        #expect(defaults.string(forKey: SettingsKeys.meetingModel) == LocalModelClassification.cohereModelID)
        #expect(backend.calls.allSatisfy { $0.hasPrefix("read ") })
    }
}
