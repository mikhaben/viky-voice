import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite("Theme modes 16-look snapshots", .serialized, .timeLimit(.minutes(4)), IsolatedSettings())
struct ThemeModesSnapshotTests {
    private struct ModeLook {
        let colors: ThemeColors
        let scheme: ColorScheme

        var theme: Theme { Theme.named(colors) }
        var appearance: NSAppearance.Name { scheme == .dark ? .darkAqua : .aqua }
        var prefix: String {
            let themeSlug = colors.theme == .folio ? "01-folio" : "02-prism"
            let modeSlug = scheme == .dark ? "dark" : "light"
            return "\(themeSlug)-\(colors.rawValue)-\(modeSlug)"
        }

        var backdrop: Color {
            let isDark = scheme == .dark
            return switch (colors, isDark) {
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

    @Test("renders General, Appearance, Transcription, Recordings, API Keys and Remove modal in all 16 looks")
    func renderAllSixteenLooksIfRequested() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["VIKY_MODES_SNAPSHOTS"], !outputDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let store = makeSyntheticStore()
        await store.whenLoaded()
        let appState = AppState(store: store)
        let backend = InMemoryKeychain()
        let defaults = SettingsPreferences.defaults
        defaults.set(WidgetStyle.voiceBars.rawValue, forKey: SettingsKeys.widgetStyle)
        defaults.set(true, forKey: SettingsKeys.widgetOverFullScreen)
        defaults.set(false, forKey: SettingsKeys.widgetLiveTranscript)
        defaults.set(true, forKey: SettingsKeys.pasteIntoOriginApp)
        defaults.set(false, forKey: SettingsKeys.pressEnterAfterPaste)
        defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set(LocalModelStore.defaultModelID, forKey: SettingsKeys.sttModel)
        defaults.set(LibraryViewMode.list.rawValue, forKey: SettingsKeys.recordingsViewMode)

        let looks: [ModeLook] = ThemeColors.allCases.flatMap { colors in
            [ModeLook(colors: colors, scheme: .light), ModeLook(colors: colors, scheme: .dark)]
        }

        try await Keychain.$backend.withValue(backend) {
            for look in looks {
                defaults.set(look.colors.theme.rawValue, forKey: SettingsKeys.appTheme)
                defaults.set(look.colors.rawValue, forKey: look.colors.theme.colorsKey)
                defaults.set(
                    (look.scheme == .dark ? AppearanceMode.dark : AppearanceMode.light).rawValue,
                    forKey: SettingsKeys.appearanceMode
                )

                for (pane, slug, offset) in [
                    (Pane.general, "general", 0),
                    (Pane.general, "general-scrolling", 16),
                    (Pane.general, "general-scrolled", 260),
                    (Pane.appearance, "appearance", 0),
                    (Pane.transcription, "transcription", 0),
                    (Pane.recordings, "recordings", 0),
                    (Pane.apiKeys, "api-keys", 0),
                ] as [(Pane, String, CGFloat)] {
                    let windowView = ModesSnapshotHost(look: look) {
                        ModesWindowShell(appState: appState, selection: pane)
                            .defaultAppStorage(defaults)
                            .themed(look.theme, colorScheme: look.scheme)
                    }
                    try await render(
                        windowView,
                        size: NSSize(width: 980, height: 760),
                        look: look,
                        scrolledBy: offset,
                        to: dirURL.appending(path: "\(look.prefix)-\(slug).png")
                    )
                }

                let modalView = ModesSnapshotHost(look: look) {
                    RemoveAllDataConfirmationSheet(
                        hasExternalRecordings: true,
                        onCancel: {},
                        onConfirm: {}
                    )
                    .themed(look.theme, colorScheme: look.scheme)
                }
                try await render(
                    modalView,
                    size: NSSize(width: 540, height: 470),
                    look: look,
                    to: dirURL.appending(path: "\(look.prefix)-modal.png")
                )
            }
        }
    }

    private func makeSyntheticStore() -> Store {
        let now = Date(timeIntervalSince1970: 1_724_500_000)
        let recordings = [
            RecordingEntry(
                id: UUID(),
                date: now,
                duration: 38,
                transcript: "Ship all eight color sets in light and dark mode with the new Appearance page.",
                transformedText: "Ship all eight color sets in light and dark mode with the new Appearance page.",
                provider: "Parakeet",
                model: "Parakeet TDT v3",
                errorMessage: nil,
                fileName: "take-1.m4a"
            ),
            RecordingEntry(
                id: UUID(),
                date: now.addingTimeInterval(-3600),
                duration: 16,
                transcript: "",
                transformedText: nil,
                provider: "Groq",
                model: "whisper-large-v3-turbo",
                errorMessage: "Groq rejected the API key. Check the key in Settings → API Keys.",
                fileName: "take-2.m4a"
            ),
        ]
        return Store(load: {
            Store.LoadedData(recordings: recordings, transformations: [], snippets: [])
        })
    }

    private func render<V: View>(
        _ view: V,
        size: NSSize,
        look: ModeLook,
        scrolledBy offset: CGFloat = 0,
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
        spinMainRunLoop(0.06)
        hosting.layoutSubtreeIfNeeded()
        if offset > 0 {
            let page = try #require(scrollViews(in: hosting).max { $0.frame.width < $1.frame.width })
            page.contentView.scroll(to: NSPoint(x: 0, y: offset))
            page.reflectScrolledClipView(page.contentView)
            spinMainRunLoop(0.1)
            hosting.layoutSubtreeIfNeeded()
        }
        CATransaction.flush()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrollViews(in: $0) }
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private struct ModesSnapshotHost<Content: View>: View {
        let look: ModeLook
        @ViewBuilder let content: () -> Content

        var body: some View {
            ZStack {
                look.backdrop
                content()
                    .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct ModesWindowShell: View {
        let appState: AppState
        @State var selection: Pane
        private let keychain = InMemoryKeychain()
        private let updates: UpdateChecker = {
            let checker = UpdateChecker()
            checker.noteNoUpdate()
            checker.noteCheckCompleted()
            return checker
        }()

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
