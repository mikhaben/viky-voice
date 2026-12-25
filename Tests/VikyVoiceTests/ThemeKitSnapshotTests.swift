import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite("Theme kit and General snapshots", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct ThemeKitSnapshotTests {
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

    @Test("renders General, compact window, kit gallery and danger zone modal in all three looks")
    func renderSnapshotsIfRequested() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["VIKY_SNAPSHOTS"], !outputDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let defaults = SettingsPreferences.defaults
        defaults.set(WidgetStyle.voiceBars.rawValue, forKey: SettingsKeys.widgetStyle)
        defaults.set(true, forKey: SettingsKeys.widgetOverFullScreen)
        defaults.set(false, forKey: SettingsKeys.widgetLiveTranscript)
        defaults.set(true, forKey: SettingsKeys.pasteIntoOriginApp)
        defaults.set(false, forKey: SettingsKeys.pressEnterAfterPaste)

        let appState = AppState(store: isolated.store)

        for look in Self.looks {
            defaults.set(look.theme.id.rawValue, forKey: SettingsKeys.appTheme)

            let mainTop = SnapshotWindowHost(
                look: look,
                content: SnapshotMainWindow(appState: appState, selection: .general)
                    .defaultAppStorage(defaults)
                    .themed(look.theme, colorScheme: look.scheme)
            )
            try await render(
                mainTop,
                size: NSSize(width: 980, height: 790),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-general-top.png")
            )

            let mainCompact = SnapshotWindowHost(
                look: look,
                content: SnapshotMainWindow(appState: appState, selection: .general)
                    .defaultAppStorage(defaults)
                    .themed(look.theme, colorScheme: look.scheme)
            )
            try await render(
                mainCompact,
                size: NSSize(width: 760, height: 650),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-general-compact.png")
            )

            let widgetDelivery = SnapshotWindowHost(
                look: look,
                content: SnapshotGeneralWidgetDelivery(appState: appState)
                    .defaultAppStorage(defaults)
                    .themed(look.theme, colorScheme: look.scheme)
            )
            try await render(
                widgetDelivery,
                size: NSSize(width: 720, height: 820),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-general-widget-delivery.png")
            )

            let dangerHost = SnapshotWindowHost(
                look: look,
                content: SnapshotGeneralStates(store: isolated.store)
                    .defaultAppStorage(defaults)
                    .themed(look.theme, colorScheme: look.scheme)
            )
            try await render(
                dangerHost,
                size: NSSize(width: 720, height: 740),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-danger-and-states.png")
            )

            let modalHost = SnapshotWindowHost(
                look: look,
                content: RemoveAllDataConfirmationSheet(
                    hasExternalRecordings: true,
                    onCancel: {},
                    onConfirm: {}
                )
                .themed(look.theme, colorScheme: look.scheme)
            )
            try await render(
                modalHost,
                size: NSSize(width: 540, height: 470),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-danger-modal.png")
            )

            let galleryHost = SnapshotWindowHost(
                look: look,
                content: ThemeKitGalleryView()
                    .themed(look.theme, colorScheme: look.scheme)
            )
            try await render(
                galleryHost,
                size: NSSize(width: 900, height: 1120),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-kit-gallery.png")
            )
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
        spinMainRunLoop(0.08)
        hosting.layoutSubtreeIfNeeded()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

private struct SnapshotWindowHost<Content: View>: View {
    let look: ThemeKitSnapshotTests.Look
    let content: Content

    var body: some View {
        ZStack {
            look.backdrop
            content
                .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SnapshotMainWindow: View {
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

private struct SnapshotGeneralWidgetDelivery: View {
    @Environment(\.theme) private var theme
    let appState: AppState
    @State private var widgetStyle: WidgetStyle = .voiceBars
    @State private var overFullScreen = true
    @State private var liveTranscript = false
    @State private var delivery: DeliveryMode = .pasteRestore
    @State private var pressEnter = false
    @State private var pasteOrigin = true

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.sectionGap) {
            HStack {
                Text("General")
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
            SettingsCard("Widget") {
                SettingRow("Widget style") {
                    SelectControl(
                        options: WidgetStyle.allCases.map { ($0.label, $0) },
                        selection: $widgetStyle,
                        minWidth: 204
                    ) { WidgetStyleSwatch(style: $0) }
                }
                RowDivider()
                SettingRow("Show over full-screen apps") {
                    ThemeToggle(isOn: $overFullScreen, label: "Show over full-screen apps")
                }
                RowDivider()
                SettingRow("Live transcript", subtitle: "Parakeet only") {
                    ThemeToggle(isOn: $liveTranscript, label: "Live transcript")
                }
            }
            SettingsCard("Delivery") {
                SettingRow("Deliver transcript") {
                    SelectControl(
                        options: DeliveryMode.allCases.map { ($0.label, $0) },
                        selection: $delivery,
                        minWidth: 214
                    )
                }
                RowDivider()
                SettingRow("Press Enter after paste") {
                    ThemeToggle(isOn: $pressEnter, label: "Press Enter after paste")
                }
                RowDivider()
                SettingRow("Paste where dictation started") {
                    ThemeToggle(isOn: $pasteOrigin, label: "Paste where dictation started")
                }
            }
            SettingsCard("Danger Zone") {
                SettingRow("Remove all data") {
                    ActionButton("Remove All Data…", role: .destructive) {}
                }
            }
        }
        .padding(32)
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

private struct SnapshotGeneralStates: View {
    @Environment(\.theme) private var theme
    let store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCard("Permissions") {
                SettingRow("Microphone") {
                    PermissionBadge(label: "Microphone")
                }
                RowDivider()
                SettingRow(
                    "Microphone (denied)",
                    subtitle: "Denied in System Settings — allow microphone access to record.",
                    alert: true
                ) {
                    ActionButton("Open System Settings") {}
                }
                RowDivider()
                SettingRow("System Audio Recording", subtitle: PermissionsMonitor.systemAudioPermissionCopy) {
                    ActionButton("Open System Settings") {}
                }
            }
            SettingsCard("Startup") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingRow("Launch at login") {
                        ThemeToggle(isOn: .constant(true), label: "Launch at login")
                    }
                    InlineStatus(
                        .warning,
                        "Approve Viky Voice in System Settings → Login Items.",
                        actionTitle: "Open System Settings"
                    ) {}
                    .padding(.bottom, 10)
                }
            }
            SettingsCard("Danger Zone (partial failure)") {
                VStack(alignment: .leading, spacing: 10) {
                    SettingRow("Remove all data") {
                        ActionButton("Remove All Data…", role: .destructive) {}
                    }
                    InlineStatus(
                        .error,
                        "Could not remove Downloaded Models, Keychain items. Use Reveal in Storage above to remove remaining files, or try again."
                    )
                    .padding(.bottom, 10)
                }
            }
        }
        .padding(28)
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

private struct ThemeKitGalleryView: View {
    @Environment(\.theme) private var theme
    @State private var toggleOn = true
    @State private var toggleOff = false
    @State private var styleSelection: WidgetStyle = .voiceBars
    @State private var deliverySelection: DeliveryMode = .pasteRestore
    @State private var segmentSelection: AppTheme = .folio
    @State private var plainText = "https://api.example.com/v1"
    @State private var emptyText = ""
    @State private var secretText = "sk-test-1234567890"
    @State private var searchText = ""
    @State private var radioSelected = true
    @State private var expanded = true
    private let confirmToast: ToastCenter = {
        let center = ToastCenter(autoDismissDelay: .seconds(60)) { _ in }
        center.show(.confirmation, "Settings saved")
        return center
    }()
    private let errorToast: ToastCenter = {
        let center = ToastCenter(autoDismissDelay: .seconds(60)) { _ in }
        center.show(.error, "Keychain write failed", actionTitle: "Retry") {}
        return center
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Kit Gallery")
                .textRole(.windowTitle)
                .foregroundStyle(.ink(.heading))

            SettingsCard("Buttons & Controls") {
                SettingRow("Action roles") {
                    HStack(spacing: 8) {
                        ActionButton("Standard") {}
                        ActionButton("Primary", role: .primary) {}
                        ActionButton("Selected", role: .selected) {}
                        ActionButton("Remove", role: .destructive) {}
                        ActionButton("Disabled") {}.disabled(true)
                    }
                }
                RowDivider()
                SettingRow("Icons, radio & disclosure") {
                    HStack(spacing: 12) {
                        IconButton(systemName: "play.fill", accessibilityLabel: "Play") {}
                        IconButton(systemName: "xmark", accessibilityLabel: "Close", filled: true) {}
                        CopyActionButton(accessibilityLabel: "Copy") {}
                        PermissionBadge(label: "Microphone")
                        SelectionRadioControl(isSelected: radioSelected, label: "Option A") { radioSelected = true }
                        SelectionRadioControl(isSelected: !radioSelected, label: "Option B") { radioSelected = false }
                        DisclosureCountButton(title: "3 parts", subject: "parts", isExpanded: $expanded)
                    }
                }
                RowDivider()
                SettingRow("Switches") {
                    HStack(spacing: 14) {
                        ThemeToggle(isOn: $toggleOn, label: "Enabled on")
                        ThemeToggle(isOn: $toggleOff, label: "Enabled off")
                        ThemeToggle(isOn: .constant(true), label: "Disabled on").disabled(true)
                        ThemeToggle(isOn: .constant(false), label: "Disabled off").disabled(true)
                    }
                }
                RowDivider()
                SettingRow("Popups") {
                    HStack(spacing: 10) {
                        SelectControl(
                            options: WidgetStyle.allCases.map { ($0.label, $0) },
                            selection: $styleSelection
                        ) { WidgetStyleSwatch(style: $0) }
                        SelectControl(
                            options: DeliveryMode.allCases.map { ($0.label, $0) },
                            selection: $deliverySelection
                        )
                    }
                }
                RowDivider()
                SettingRow("Segments") {
                    SegmentedControl(
                        options: AppTheme.allCases.map { ($0.label, $0) },
                        selection: $segmentSelection
                    )
                }
            }

            SettingsCard("Text Entry") {
                SettingRow("Standard & placeholder") {
                    HStack(spacing: 10) {
                        EntryField(placeholder: "API endpoint", text: $plainText, width: 230)
                        EntryField(placeholder: "Placeholder", text: $emptyText, width: 170)
                    }
                }
                RowDivider()
                SettingRow("Secure clearable & search") {
                    HStack(spacing: 10) {
                        EntryField(
                            placeholder: "API key",
                            text: $secretText,
                            isSecure: true,
                            width: 190,
                            clearable: true
                        )
                        EntryField(
                            placeholder: "Search…",
                            text: $searchText,
                            leadingIcon: "magnifyingglass",
                            width: 170
                        )
                    }
                }
            }

            SettingsCard("Inline Status") {
                VStack(spacing: 8) {
                    InlineStatus(.working, "Checking for updates…")
                    InlineStatus(.progress(0.62), "Downloading Parakeet v3…")
                    InlineStatus(.info, "Recordings stay on this Mac unless you choose a cloud provider.")
                    InlineStatus(.success, "Key verified with Groq.")
                    InlineStatus(.warning, "Microphone access is required.", actionTitle: "Open Settings") {}
                    InlineStatus(.error, "Provider rejected the API key.", actionTitle: "Open API Keys") {}
                }
                .padding(.vertical, 10)
            }

            HStack(spacing: 16) {
                ToastOverlay(center: confirmToast)
                ToastOverlay(center: errorToast)
            }
        }
        .padding(26)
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
