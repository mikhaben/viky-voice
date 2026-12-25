import AppKit
import Foundation
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite("Viky Voice pane renders", .serialized, .timeLimit(.minutes(5)), IsolatedSettings())
struct VikyVoicePaneRenderTests {
    private struct Look {
        let colors: ThemeColors
        let scheme: ColorScheme

        var theme: Theme { Theme.named(colors) }
        var appearance: NSAppearance.Name { scheme == .dark ? .darkAqua : .aqua }
        var slug: String {
            let themeName = colors.theme == .folio ? "01-folio" : "02-prism"
            let mode = scheme == .dark ? "dark" : "light"
            return "\(themeName)-\(colors.rawValue)-\(mode)"
        }

        var backdrop: Color {
            let dark = scheme == .dark
            return switch (colors, dark) {
            case (.lilac, false): Color(red: 0.90, green: 0.88, blue: 0.89)
            case (.lilac, true): Color(red: 0.21, green: 0.17, blue: 0.22)
            case (.herbarium, false): Color(red: 0.80, green: 0.82, blue: 0.75)
            case (.herbarium, true): Color(red: 0.14, green: 0.19, blue: 0.17)
            case (.carbon, false): Color(red: 0.76, green: 0.82, blue: 0.88)
            case (.carbon, true): Color(red: 0.08, green: 0.13, blue: 0.23)
            case (.quince, false): Color(red: 0.91, green: 0.74, blue: 0.56)
            case (.quince, true): Color(red: 0.30, green: 0.12, blue: 0.13)
            case (.dusk, false): Color(red: 0.62, green: 0.69, blue: 0.80)
            case (.dusk, true): Color(red: 0.16, green: 0.19, blue: 0.30)
            case (.lagoon, false): Color(red: 0.56, green: 0.86, blue: 0.87)
            case (.lagoon, true): Color(red: 0.04, green: 0.22, blue: 0.32)
            case (.flare, false): Color(red: 0.96, green: 0.75, blue: 0.56)
            case (.flare, true): Color(red: 0.35, green: 0.13, blue: 0.22)
            case (.laser, false): Color(red: 0.88, green: 0.95, blue: 0.76)
            case (.laser, true): Color(red: 0.16, green: 0.13, blue: 0.21)
            }
        }
    }

    @Test("renders the Viky Voice pane offscreen when VIKY_PANE_RENDERS is set")
    func renderPaneIfRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["VIKY_PANE_RENDERS"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        for colors in [ThemeColors.lilac, .dusk] {
            for scheme in [ColorScheme.light, .dark] {
                let look = Look(colors: colors, scheme: scheme)
                for updateAvailable in [false, true] {
                    let isolated = IsolatedStore()
                    defer { isolated.removeFiles() }
                    let updates = UpdateChecker()
                    if updateAvailable { updates.noteUpdateFound() } else { updates.noteNoUpdate() }
                    updates.noteCheckCompleted()
                    try await render(
                        BackdropHost(look: look) {
                            PaneWindowHost(appState: AppState(store: isolated.store), updates: updates)
                                .themed(look.theme, colorScheme: look.scheme)
                        },
                        size: NSSize(width: 988, height: 798),
                        look: look,
                        to: folder.appending(
                            path: "pane-\(updateAvailable ? "update-available" : "up-to-date")-\(look.slug).png"))
                }
            }
        }
    }

    private func render<V: View>(
        _ view: V,
        size: NSSize,
        look: Look,
        to url: URL
    ) async throws {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.appearance = NSAppearance(named: look.appearance)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look.appearance)
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer { window.close() }

        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(130))
        hosting.layoutSubtreeIfNeeded()
        CATransaction.flush()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    private struct BackdropHost<Content: View>: View {
        let look: Look
        @ViewBuilder let content: () -> Content

        var body: some View {
            ZStack {
                look.backdrop
                content()
                    .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct PaneWindowHost: View {
        let appState: AppState
        let updates: UpdateChecker
        @State private var selection = Pane.about
        private let keychain = InMemoryKeychain()

        var body: some View {
            MainWindowShell(
                store: appState.store,
                appState: appState,
                selection: $selection,
                permissions: PermissionsMonitor.shared,
                updates: updates,
                toasts: ToastCenter(),
                keychainBackend: keychain
            )
        }
    }
}
