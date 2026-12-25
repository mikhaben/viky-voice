import AppKit
import SwiftUI
import Testing
import VikyEngineAppleTTS
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Settings snapshots", .serialized, .timeLimit(.minutes(3)), IsolatedSettings())
struct SettingsSnapshotTests {
    fileprivate struct Look {
        let slug: String
        let theme: Theme
        let scheme: ColorScheme
        let appearance: NSAppearance.Name
        let backdrop: Color
    }

    private static let looks: [Look] = [
        Look(
            slug: "folio",
            theme: .folio,
            scheme: .light,
            appearance: .aqua,
            backdrop: Color(red: 0.894, green: 0.875, blue: 0.886)
        ),
        Look(
            slug: "prism-light",
            theme: .prism,
            scheme: .light,
            appearance: .aqua,
            backdrop: Color(red: 0.62, green: 0.69, blue: 0.80)
        ),
        Look(
            slug: "prism-dark",
            theme: .prism,
            scheme: .dark,
            appearance: .darkAqua,
            backdrop: Color(red: 0.16, green: 0.19, blue: 0.30)
        ),
    ]

    @Test("renders every P2a settings pane and distinct state in all three looks")
    func renderSettingsSnapshots() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["VIKY_SNAPSHOTS"], !outputDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let appState = AppState(store: isolated.store)
        let backend = InMemoryKeychain()
        let textModels = LocalTextModelStore(
            root: isolated.directory.appending(path: "text"),
            transfer: { _, _, _ in throw CancellationError() }
        )
        await textModels.whenScanned()

        try await Keychain.$backend.withValue(backend) {
            for look in Self.looks {
                try await renderSettingsPanes(
                    look: look,
                    appState: appState,
                    backend: backend,
                    textModels: textModels,
                    dirURL: dirURL
                )
                try await renderStateGallery(
                    look: look,
                    appState: appState,
                    backend: backend,
                    dirURL: dirURL
                )
            }
        }
    }

    private func renderSettingsPanes(
        look: Look,
        appState: AppState,
        backend: InMemoryKeychain,
        textModels: LocalTextModelStore,
        dirURL: URL
    ) async throws {
        let suite = "p2a-snap-\(look.slug)-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(look.theme.id.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set(LocalModelStore.defaultModelID, forKey: SettingsKeys.sttModel)
        defaults.set(TTSProviderKind.system.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(true, forKey: SettingsKeys.meetingUsesDictationShortcuts)
        defaults.set(MeetingProviderKind.localParakeet.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(true, forKey: SettingsKeys.mcpServerEnabled)
        defaults.set(52737, forKey: SettingsKeys.mcpServerPort)
        defaults.set(true, forKey: SettingsKeys.mcpRequireAuth)
        defaults.set("Kubernetes, Figma, gRPC", forKey: SettingsKeys.personalizationVocabulary)
        defaults.set("Software engineer working on macOS apps.", forKey: SettingsKeys.sttContextPrompt)

        let aboutChecker = UpdateChecker()
        aboutChecker.noteNoUpdate()
        aboutChecker.noteCheckCompleted()

        try await renderPane(
            title: "Viky Voice",
            look: look,
            size: NSSize(width: 720, height: 640),
            to: dirURL.appending(path: "\(look.slug)-about.png")
        ) {
            AboutView(updates: aboutChecker)
        }

        try await renderPane(
            title: "API Keys",
            look: look,
            size: NSSize(width: 720, height: 820),
            to: dirURL.appending(path: "\(look.slug)-api-keys.png")
        ) {
            APIKeysSettingsView(keychainBackend: backend)
        }

        try await renderPane(
            title: "Recording",
            look: look,
            size: NSSize(width: 720, height: 640),
            to: dirURL.appending(path: "\(look.slug)-recording.png")
        ) {
            RecordingSettingsView(
                appState: appState,
                defaults: defaults,
                cardCenter: WidgetCardCenter(),
                initialDevices: [
                    MicrophoneDevice(id: "builtin", name: "MacBook Pro Microphone", modelID: "builtin-model")
                ]
            )
        }

        try await renderPane(
            title: "Personalization",
            look: look,
            size: NSSize(width: 720, height: 520),
            to: dirURL.appending(path: "\(look.slug)-personalization.png")
        ) {
            PersonalizationSettingsView(defaults: defaults)
        }

        try await renderPane(
            title: "Shortcuts",
            look: look,
            size: NSSize(width: 720, height: 860),
            to: dirURL.appending(path: "\(look.slug)-shortcuts.png")
        ) {
            ShortcutsSettingsView(defaults: defaults)
        }

        try await renderPane(
            title: "Transcription",
            look: look,
            size: NSSize(width: 720, height: 880),
            to: dirURL.appending(path: "\(look.slug)-transcription.png")
        ) {
            TranscriptionSettingsView(appState: appState, keychainBackend: backend, selectionDefaults: defaults)
        }

        try await renderPane(
            title: "Voice",
            look: look,
            size: NSSize(width: 720, height: 540),
            to: dirURL.appending(path: "\(look.slug)-voice.png")
        ) {
            VoiceSettingsView(appState: appState, defaults: defaults, keychainBackend: backend)
        }

        try await renderPane(
            title: "Meetings",
            look: look,
            size: NSSize(width: 720, height: 900),
            to: dirURL.appending(path: "\(look.slug)-meetings.png")
        ) {
            MeetingsSettingsView(appState: appState, keychainBackend: backend, defaults: defaults)
                .environment(\.localTextModelStore, textModels)
        }

        try await renderPane(
            title: "MCP Server",
            look: look,
            size: NSSize(width: 720, height: 780),
            to: dirURL.appending(path: "\(look.slug)-mcp.png")
        ) {
            MCPSettingsView(
                defaults: defaults,
                statusOverride: .running(port: 52737),
                tokenOverride: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab1000"
            )
        }

        try await render(
            SnapshotBackdrop(look: look) {
                VoiceCloneSheet(appState: appState, store: ClonedVoiceStore.shared, onCreated: { _ in })
                    .themed(look.theme, colorScheme: look.scheme)
            },
            size: NSSize(width: 560, height: 540),
            look: look,
            to: dirURL.appending(path: "\(look.slug)-voice-clone-sheet.png")
        )

        try await render(
            SnapshotBackdrop(look: look) {
                VoiceDesignSheet(model: "gemini-2.5-flash-preview-tts", onCreated: { _ in })
                    .themed(look.theme, colorScheme: look.scheme)
            },
            size: NSSize(width: 540, height: 480),
            look: look,
            to: dirURL.appending(path: "\(look.slug)-voice-design-sheet.png")
        )
    }

    private func renderStateGallery(
        look: Look,
        appState: AppState,
        backend: InMemoryKeychain,
        dirURL: URL
    ) async throws {
        let suite = "p2a-states-\(look.slug)-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("missing-usb-uid", forKey: SettingsKeys.inputDeviceID)
        defaults.set("missing-usb-model", forKey: SettingsKeys.inputDeviceModelID)
        let cardCenter = WidgetCardCenter()
        cardCenter.postError(
            EngineFailure(
                module: .audioInput,
                kind: .recoverable,
                code: "no-input-device",
                message: "No microphone is available right now."
            )
        )

        try await renderPane(
            title: "Recording (error & missing pin)",
            look: look,
            size: NSSize(width: 720, height: 680),
            to: dirURL.appending(path: "\(look.slug)-state-recording-errors.png")
        ) {
            RecordingSettingsView(
                appState: appState,
                defaults: defaults,
                cardCenter: cardCenter,
                initialDevices: [
                    MicrophoneDevice(id: "builtin", name: "MacBook Pro Microphone", modelID: "builtin-model")
                ]
            )
        }

        defaults.set(false, forKey: SettingsKeys.mcpRequireAuth)
        try await renderPane(
            title: "MCP Server (error & unauthenticated)",
            look: look,
            size: NSSize(width: 720, height: 620),
            to: dirURL.appending(path: "\(look.slug)-state-mcp-error.png")
        ) {
            MCPSettingsView(
                defaults: defaults,
                statusOverride: .error("Port 52737 is already in use by another process."),
                tokenOverride: ""
            )
        }

        defaults.set(true, forKey: SettingsKeys.mcpRequireAuth)
        try await renderPane(
            title: "MCP Server (starting & missing token)",
            look: look,
            size: NSSize(width: 720, height: 620),
            to: dirURL.appending(path: "\(look.slug)-state-mcp-starting.png")
        ) {
            MCPSettingsView(
                defaults: defaults,
                statusOverride: .starting,
                tokenOverride: ""
            )
        }

        let failedUpdater = UpdateChecker()
        failedUpdater.noteCheckFailed("The Internet connection appears to be offline.")
        try await renderPane(
            title: "Viky Voice (update failed)",
            look: look,
            size: NSSize(width: 720, height: 640),
            to: dirURL.appending(path: "\(look.slug)-state-about-failed.png")
        ) {
            AboutView(updates: failedUpdater)
        }

        defaults.set("legacy-removed-provider", forKey: SettingsKeys.meetingProvider)
        defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
        defaults.set("legacy-summary-provider", forKey: SettingsKeys.meetingSummaryProvider)
        try await renderPane(
            title: "Meetings (unsupported providers)",
            look: look,
            size: NSSize(width: 720, height: 760),
            to: dirURL.appending(path: "\(look.slug)-state-meetings-unsupported.png")
        ) {
            MeetingsSettingsView(appState: appState, keychainBackend: backend, defaults: defaults)
        }

        try await renderPane(
            title: "API Key & Model States",
            look: look,
            size: NSSize(width: 720, height: 740),
            to: dirURL.appending(path: "\(look.slug)-state-key-and-model.png")
        ) {
            SettingsPane {
                SettingsCard("API Key Verification States") {
                    InlineStatus(.working, "Checking key with OpenAI…")
                        .padding(.vertical, 6)
                    RowDivider()
                    InlineStatus(.success, "Key works")
                        .padding(.vertical, 6)
                    RowDivider()
                    InlineStatus(.error, "Key rejected by Groq — stored anyway. Check the key and save again.")
                        .padding(.vertical, 6)
                    RowDivider()
                    InlineStatus(.warning, "Couldn't check key (offline?) — stored anyway.", actionTitle: "Retry check")
                    {}
                    .padding(.vertical, 6)
                }
                SettingsCard("Model Row States") {
                    ModelDownloadRow(
                        title: "Parakeet TDT v3",
                        isDownloaded: false,
                        progress: 0.0,
                        errorMessage: nil,
                        onDownload: {},
                        onDelete: {},
                        onCancel: {}
                    ) {
                        Text("~483 MB · Preparing")
                            .textRole(.detail)
                            .foregroundStyle(.ink(.faint))
                    }
                    RowDivider()
                    ModelDownloadRow(
                        title: "Whisper Large v3 Turbo",
                        isDownloaded: false,
                        progress: 1.0,
                        errorMessage: nil,
                        onDownload: {},
                        onDelete: {},
                        onCancel: {}
                    ) {
                        Text("~646 MB · Verifying")
                            .textRole(.detail)
                            .foregroundStyle(.ink(.faint))
                    }
                    RowDivider()
                    ModelDownloadRow(
                        title: "Qwen3 4B",
                        isDownloaded: true,
                        progress: nil,
                        errorMessage: "In use by a transformation — try again when it finishes.",
                        onDownload: {},
                        onDelete: {},
                        isRemoving: true
                    ) {
                        Text("2.5 GB")
                            .textRole(.detail)
                            .foregroundStyle(.ink(.faint))
                    }
                }
            }
        }
    }

    private func renderPane<Content: View>(
        title: String,
        look: Look,
        size: NSSize,
        to url: URL,
        @ViewBuilder content: @escaping () -> Content
    ) async throws {
        let view = SnapshotBackdrop(look: look) {
            SnapshotSettingsPage(title: title, content: content)
                .themed(look.theme, colorScheme: look.scheme)
        }
        try await render(view, size: size, look: look, to: url)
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
        let motionViews = Self.findMotionViews(in: hosting)
        if !motionViews.isEmpty {
            for motionView in motionViews {
                await motionView.preparation?.value
            }
            try? await Task.sleep(for: .milliseconds(180))
        }
        spinMainRunLoop(0.08)
        hosting.layoutSubtreeIfNeeded()
        CATransaction.flush()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    private static func findMotionViews(in root: NSView) -> [WidgetMotionView] {
        var found: [WidgetMotionView] = []
        if let motion = root as? WidgetMotionView {
            found.append(motion)
        }
        for child in root.subviews {
            found.append(contentsOf: findMotionViews(in: child))
        }
        return found
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

private struct SnapshotBackdrop<Content: View>: View {
    let look: SettingsSnapshotTests.Look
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

private struct SnapshotSettingsPage<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: theme.metrics.sectionGap) {
                HStack {
                    Text(title)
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
