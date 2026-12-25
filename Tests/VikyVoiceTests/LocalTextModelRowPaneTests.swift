import AppKit
import SwiftUI
import Testing
import VikyEngineAppleSupport

@testable import VikyVoice

final class HalfwayTransfer: Sendable {
    let parked = ParkedTransfer()

    var transfer: GGUFModelProvisioner.Transfer {
        let inner = parked.transfer
        return { source, destination, received in
            received(LocalTextModelCatalog.qwen3Instruct.byteCount / 2)
            try await inner(source, destination) { _ in }
        }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct LocalTextModelRowPaneTests {
    private let model = LocalTextModelCatalog.qwen3Instruct
    private let renderDirectory = ProcessInfo.processInfo.environment["VIKY_RENDER_DIR"]

    private struct Pane {
        let window: NSWindow
        let hosting: NSHostingView<AnyView>
    }

    private func host(_ view: some View, size: NSSize) async -> Pane {
        let hosting = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        hosting.sizingOptions = []
        hosting.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 120, y: 120), size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        await pump(0.4)
        return Pane(window: window, hosting: hosting)
    }

    private func pump(_ seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            spinMainRunLoop(0.01)
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func pressControl(label: String, in pane: Pane) async throws {
        pane.hosting.layoutSubtreeIfNeeded()
        let control = try #require(
            AccessibilityTestSupport.find(in: pane.hosting, label: label, role: .button)
                ?? AccessibilityTestSupport.find(in: pane.hosting, label: label)
        )
        #expect(AccessibilityTestSupport.press(control, in: pane.window))
        await pump(0.3)
    }

    private func cleanupDefaults(suite: String) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(MeetingProviderKind.localParakeet.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(true, forKey: SettingsKeys.meetingCleanupEnabled)
        defaults.set(TransformProviderKind.local.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
        defaults.set(model.id, forKey: SettingsKeys.meetingCleanupModel)
        return defaults
    }

    private func snapshot(_ pane: Pane, _ name: String) throws {
        guard let renderDirectory else { return }
        let view = pane.hosting
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: renderDirectory).appending(path: "\(name).png"))
    }

    private func panes(store: LocalTextModelStore, appState: AppState, defaults: UserDefaults) async -> (Pane, Pane) {
        let preset = TransformationPreset(
            id: UUID(),
            name: "Local",
            provider: .local,
            model: model.id,
            systemPrompt: "Fix punctuation."
        )
        let keychain = InMemoryKeychain()
        let editor = await host(
            TransformationEditorView(title: "Edit Preset", keychainBackend: keychain, preset: preset) { _ in }
                .environment(\.localTextModelStore, store),
            size: NSSize(width: 460, height: 580)
        )
        let meetings = await host(
            MeetingsSettingsView(appState: appState, keychainBackend: keychain)
                .environment(\.localTextModelStore, store)
                .defaultAppStorage(defaults)
                .frame(width: 640, height: 900)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14)),
            size: NSSize(width: 640, height: 900)
        )
        return (editor, meetings)
    }

    private func close(_ panes: (Pane, Pane)) {
        panes.0.window.close()
        panes.1.window.close()
    }

    @Test func bothPanesShowOneSharedStoreThroughMissingProgressAndError() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "local-text-panes-\(UUID().uuidString)")
        try TestDataRoot.requireInside(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let halfway = HalfwayTransfer()
        let store = LocalTextModelStore(root: root, transfer: halfway.transfer)
        await store.whenScanned()
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await appState.store.whenLoaded()

        let suite = root.appending(path: "defaults").path
        let defaults = try cleanupDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let shown = await panes(store: store, appState: appState, defaults: defaults)
        defer { close(shown) }
        try snapshot(shown.0, "transformations-missing")
        try snapshot(shown.1, "meeting-cleanup-missing")
        #expect(store.isInstalled(model.id) == false)

        try await pressControl(label: "Download", in: shown.0)
        for _ in 0..<100 where store.progress(model.id) ?? 0 < 0.4 { await pump(0.02) }
        try snapshot(shown.0, "transformations-downloading")
        try snapshot(shown.1, "meeting-cleanup-downloading")
        #expect(halfway.parked.calls == 1)
        #expect(store.progress(model.id) == 0.45)

        halfway.parked.release()
        for _ in 0..<200 where store.error(model.id) == nil { await pump(0.02) }
        try snapshot(shown.0, "transformations-error")
        try snapshot(shown.1, "meeting-cleanup-error")
        #expect(store.error(model.id)?.contains("expected \(model.byteCount)") == true)
        #expect(store.isInstalled(model.id) == false)
    }

    @Test(.enabled(if: LocalTextWeights.available))
    func bothPanesShowTheInstalledModelAndDeleteFromEitherRemovesItForBoth() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "local-text-panes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try await LocalTextWeights.install(model, root: root)
        let store = LocalTextModelStore(root: root, transfer: { _, _, _ in throw CancellationError() })
        await store.whenScanned()
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await appState.store.whenLoaded()

        let suite = root.appending(path: "defaults").path
        let defaults = try cleanupDefaults(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let shown = await panes(store: store, appState: appState, defaults: defaults)
        defer { close(shown) }
        try snapshot(shown.0, "transformations-installed")
        try snapshot(shown.1, "meeting-cleanup-installed")
        #expect(store.isInstalled(model.id))

        let deleteButton = try #require(
            AccessibilityTestSupport.find(in: shown.1.hosting, label: "Delete download", role: .button)
        )
        #expect(AccessibilityTestSupport.press(deleteButton, in: shown.1.window))
        for _ in 0..<200 where store.isInstalled(model.id) { await pump(0.02) }
        try snapshot(shown.0, "transformations-after-delete")
        #expect(store.isInstalled(model.id) == false)
        try snapshot(shown.1, "meeting-cleanup-after-delete")
    }
}
