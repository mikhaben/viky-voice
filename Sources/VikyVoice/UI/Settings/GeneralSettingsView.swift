import AVFoundation
import AppKit
import SwiftUI

struct GeneralSettingsView: MainWindowPage {
    static var pane: Pane { .general }

    @Environment(\.pageVisibility) var pageVisibility
    let appState: AppState
    @AppStorage(SettingsKeys.copyToClipboard) private var copyToClipboard = SettingsDefaults.copyToClipboard
    @AppStorage(SettingsKeys.pasteAtCursor) private var pasteAtCursor = SettingsDefaults.pasteAtCursor
    @AppStorage(SettingsKeys.pressEnterAfterPaste) private var pressEnterAfterPaste = SettingsDefaults
        .pressEnterAfterPaste
    @AppStorage(SettingsKeys.restoreClipboard) private var restoreClipboard = SettingsDefaults.restoreClipboard
    @AppStorage(SettingsKeys.pasteIntoOriginApp) private var pasteIntoOriginApp = SettingsDefaults.pasteIntoOriginApp
    @AppStorage(SettingsKeys.launchAtLogin) private var launchAtLogin = SettingsDefaults.launchAtLogin
    @AppStorage(SettingsKeys.widgetOverFullScreen) private var widgetOverFullScreen = SettingsDefaults
        .widgetOverFullScreen
    @AppStorage(SettingsKeys.widgetLiveTranscript) private var widgetLiveTranscript = SettingsDefaults
        .widgetLiveTranscript
    @AppStorage(SettingsKeys.soundsEnabled) private var soundsEnabled = SettingsDefaults.soundsEnabled
    @AppStorage(SettingsKeys.startSoundName) private var startSoundName = SettingsDefaults.startSoundName
    @AppStorage(SettingsKeys.stopSoundName) private var stopSoundName = SettingsDefaults.stopSoundName
    @AppStorage(SettingsKeys.completeSoundName) private var completeSoundName = SettingsDefaults.completeSoundName
    @State private var sounds: [String] = SystemSounds.cachedAvailable() ?? []
    @State private var hookLoginState: LoginItem.RegistrationState?
    @State private var loginFeedHolder = PageDataFeedHolder<LoginItem.RegistrationState?>()
    #if DEBUG
        @AppStorage(SettingsKeys.debugModeEnabled) private var debugModeEnabled = SettingsDefaults.debugModeEnabled
    #endif

    private let permissions = PermissionsMonitor.shared
    private let loginItemStore = LoginItemStore.shared
    var permissionOverride: PermissionSnapshot?
    var loginStateOverride: LoginItem.RegistrationState?
    var hooks: MainWindowPageHooks?

    struct PermissionSnapshot: Sendable {
        let micStatus: AVAuthorizationStatus
        let pasteGranted: Bool
    }

    init(
        appState: AppState,
        permissionOverride: PermissionSnapshot? = nil,
        loginStateOverride: LoginItem.RegistrationState? = nil,
        hooks: MainWindowPageHooks? = nil
    ) {
        self.appState = appState
        self.permissionOverride = permissionOverride
        self.loginStateOverride = loginStateOverride
        self.hooks = hooks
    }

    func handlePageShown() {}

    private func pollPermissions() async {
        guard permissionOverride == nil else { return }
        let interval = hooks?.generalPollInterval ?? .milliseconds(1500)
        while !Task.isCancelled {
            permissions.refresh()
            hooks?.onGeneralPermissionPoll?()
            try? await Task.sleep(for: interval)
        }
    }

    var pageContent: some View {
        SettingsPane {
            permissionsSection
            startupSection
            widgetSection
            soundsSection
            deliverySection
            StorageSettingsSection(store: appState.store)
            #if DEBUG
                diagnosticsSection
            #endif
        }
        .pageTask {
            await pollPermissions()
        }
        .onDisappear {
            loginFeedHolder.stop()
        }
    }

    private var permissionsSection: some View {
        SettingsCard("Permissions") {
            MicPermissionRow(
                permissions: permissions,
                overrideStatus: permissionOverride?.micStatus,
                hooks: hooks
            )
            RowDivider()
            PastePermissionRow(
                permissions: permissions,
                overrideGranted: permissionOverride?.pasteGranted,
                hooks: hooks
            )
            RowDivider()
            SettingRow("System Audio Recording", subtitle: PermissionsMonitor.systemAudioPermissionCopy) {
                ActionButton("Open System Settings") { permissions.openSystemAudioSettings() }
            }
        }
    }

    private var startupSection: some View {
        let liveLoginState = loginFeedHolder.resolve(
            visibility: pageVisibility,
            pane: .general,
            hooks: hooks,
            read: { loginItemStore.registrationState }
        ).value
        let effectiveState = loginStateOverride ?? hookLoginState ?? liveLoginState
        let isUnavailable: Bool =
            if case .unavailable = effectiveState { true } else { false }
        let showsBanner: Bool =
            switch effectiveState {
            case .none, .enabled, .disabled: false
            case .requiresApproval, .unavailable, .failed: true
            }
        return SettingsCard("Startup") {
            VStack(alignment: .leading, spacing: 2) {
                SettingRow("Launch at login", compactBottom: showsBanner) {
                    ThemeToggle(isOn: loginItemBinding, label: "Launch at login")
                        .disabled(isUnavailable)
                }
                loginStatusBanner(effectiveState)
            }
            RowDivider()
            SettingRow("Welcome tour") {
                ActionButton("Show") { WelcomeWindowController.shared.present(.tour) }
            }
        }
        .onPageAppear {
            guard loginStateOverride == nil else { return }
            if let provider = hooks?.generalLoginStateProvider {
                let updated = provider()
                if hookLoginState != updated { hookLoginState = updated }
                switch updated {
                case .enabled, .requiresApproval:
                    if !launchAtLogin { launchAtLogin = true }
                case .disabled, .unavailable:
                    if launchAtLogin { launchAtLogin = false }
                case .failed:
                    break
                }
            } else {
                loginItemStore.refresh()
            }
        }
    }

    private var loginItemBinding: Binding<Bool> {
        Binding {
            launchAtLogin
        } set: { requested in
            guard loginStateOverride == nil else { return }
            launchAtLogin = requested
            loginItemStore.setEnabled(requested)
        }
    }

    @ViewBuilder
    private func loginStatusBanner(_ state: LoginItem.RegistrationState?) -> some View {
        switch state {
        case .none, .enabled, .disabled:
            EmptyView()
        case .requiresApproval:
            InlineStatus(
                .warning,
                "Approve Viky Voice in System Settings → Login Items.",
                actionTitle: "Open System Settings"
            ) {
                LoginItem.openLoginItemsSettings()
            }
            .padding(.bottom, 10)
        case .unavailable(let reason):
            InlineStatus(.warning, reason)
                .padding(.bottom, 10)
        case .failed(let message):
            InlineStatus(.error, "Couldn't update login item: \(message)")
                .padding(.bottom, 10)
        }
    }

    private var widgetSection: some View {
        SettingsCard("Widget") {
            SettingRow("Show over full-screen apps") {
                ThemeToggle(isOn: $widgetOverFullScreen, label: "Show over full-screen apps")
            }
            .onChange(of: widgetOverFullScreen) { _, _ in
                StatusWidgetController.shared.refreshFullScreenBehavior()
            }
            RowDivider()
            SettingRow("Live transcript", subtitle: "Parakeet only") {
                ThemeToggle(isOn: $widgetLiveTranscript, label: "Live transcript")
            }
        }
    }

    private var soundsSection: some View {
        SettingsCard("Sounds") {
            SettingRow("Enable sounds") {
                ThemeToggle(isOn: $soundsEnabled, label: "Enable sounds")
            }
            RowDivider()
            soundRow("Start", selection: $startSoundName)
            RowDivider()
            soundRow("Stop", selection: $stopSoundName)
            RowDivider()
            soundRow("Complete", selection: $completeSoundName)
        }
        .pageTask {
            let available = await SystemSounds.loadAvailable(forceRefresh: true)
            guard !Task.isCancelled else { return }
            if sounds != available { sounds = available }
        }
    }

    private var deliverySection: some View {
        SettingsCard("Delivery") {
            SettingRow("Deliver transcript") {
                SelectControl(
                    options: DeliveryMode.allCases.map { ($0.label, $0) },
                    selection: deliveryModeBinding,
                    minWidth: 214
                )
            }
            RowDivider()
            SettingRow("Press Enter after paste", subtitle: pressEnterSubtitle) {
                ThemeToggle(isOn: $pressEnterAfterPaste, label: "Press Enter after paste")
            }
            .disabled(deliveryMode == .copyOnly)
            .opacity(deliveryMode == .copyOnly ? 0.5 : 1)
            RowDivider()
            SettingRow("Paste where dictation started", subtitle: pasteIntoOriginSubtitle) {
                ThemeToggle(isOn: $pasteIntoOriginApp, label: "Paste where dictation started")
            }
            .disabled(deliveryMode == .copyOnly)
            .opacity(deliveryMode == .copyOnly ? 0.5 : 1)
        }
        .onPageAppear {
            if !pasteAtCursor, !copyToClipboard { copyToClipboard = true }
        }
    }

    #if DEBUG
        private var diagnosticsSection: some View {
            SettingsCard("Diagnostics") {
                SettingRow(
                    "Debug mode",
                    subtitle: "Write a detailed session log to disk for troubleshooting. "
                        + "Includes your dictated text — keep off unless you're diagnosing an issue."
                ) {
                    ThemeToggle(isOn: $debugModeEnabled, label: "Debug mode")
                }
                .onChange(of: debugModeEnabled) { _, on in DebugModeController.shared.setEnabled(on) }
                RowDivider()
                SettingRow("Debug logs") {
                    ActionButton("Open") { NSWorkspace.shared.open(DebugFileSink.logsDirectory) }
                }
            }
        }
    #endif

    private var deliveryMode: DeliveryMode {
        DeliveryMode.resolve(
            copy: copyToClipboard, paste: pasteAtCursor, restore: restoreClipboard)
    }

    private var deliveryModeBinding: Binding<DeliveryMode> {
        Binding(
            get: { deliveryMode },
            set: { mode in
                copyToClipboard = mode.storage.copy
                pasteAtCursor = mode.storage.paste
                restoreClipboard = mode.storage.restore
            })
    }

    private var pressEnterSubtitle: String? {
        deliveryMode == .copyOnly ? "Not applied — nothing is pasted in copy-only mode" : nil
    }

    private var pasteIntoOriginSubtitle: String? {
        deliveryMode == .copyOnly ? "Not applied — nothing is pasted in copy-only mode" : nil
    }

    private func soundOptions(including selected: String) -> [(String, String)] {
        if sounds.isEmpty {
            return selected.isEmpty ? [] : [(selected, selected)]
        }
        var options = sounds.map { ($0, $0) }
        if !selected.isEmpty, !sounds.contains(selected) {
            options.insert((selected, selected), at: 0)
        }
        return options
    }

    private func soundRow(_ label: String, selection: Binding<String>) -> some View {
        SettingRow(label) {
            HStack(spacing: 6) {
                IconButton(
                    systemName: "play.fill",
                    accessibilityLabel: "Preview \(label) sound",
                    size: 32,
                    iconSize: 12
                ) {
                    SystemSounds.play(selection.wrappedValue)
                }
                SelectControl(
                    options: soundOptions(including: selection.wrappedValue),
                    selection: selection,
                    minWidth: 148
                )
            }
        }
        .disabled(!soundsEnabled)
        .opacity(soundsEnabled ? 1 : 0.5)
        .onChange(of: selection.wrappedValue) { _, name in SystemSounds.play(name) }
    }
}

private struct MicPermissionRow: View {
    @Environment(\.pageVisibility) private var pageVisibility
    let permissions: PermissionsMonitor
    let overrideStatus: AVAuthorizationStatus?
    let hooks: MainWindowPageHooks?
    @State private var feedHolder = PageDataFeedHolder<AVAuthorizationStatus?>()

    var body: some View {
        let status = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .general,
            hooks: hooks,
            read: { overrideStatus ?? permissions.micStatus }
        ).value
        let isGranted = status == .authorized
        let isKnown = status != nil
        SettingRow(
            "Microphone",
            subtitle: subtitle(for: status),
            alert: isKnown && !isGranted
        ) {
            control(for: status)
        }
        .onDisappear { feedHolder.stop() }
    }

    private func subtitle(for status: AVAuthorizationStatus?) -> String? {
        switch status {
        case .none, .authorized:
            nil
        case .denied, .restricted:
            "Denied in System Settings — allow microphone access to record."
        default:
            "Required to record your voice"
        }
    }

    @ViewBuilder
    private func control(for status: AVAuthorizationStatus?) -> some View {
        switch status {
        case .none:
            Color.clear.frame(width: 34, height: 34)
        case .authorized:
            PermissionBadge(label: "Microphone")
        case .denied, .restricted:
            ActionButton("Open System Settings") { permissions.openMicSettings() }
        default:
            HStack(spacing: 6) {
                ActionButton("Grant…") { permissions.requestMic() }
                IconButton(
                    systemName: "gearshape",
                    accessibilityLabel: "Open Microphone Settings"
                ) {
                    permissions.openMicSettings()
                }
                .help("Open System Settings")
            }
        }
    }
}

private struct PastePermissionRow: View {
    @Environment(\.pageVisibility) private var pageVisibility
    let permissions: PermissionsMonitor
    let overrideGranted: Bool?
    let hooks: MainWindowPageHooks?
    @State private var feedHolder = PageDataFeedHolder<Bool?>()

    var body: some View {
        let granted = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .general,
            hooks: hooks,
            read: { overrideGranted ?? permissions.pasteGrantedState }
        ).value
        let isKnown = granted != nil
        SettingRow(
            "Paste at cursor",
            subtitle: granted == false
                ? "Required to paste transcripts (System Settings → Accessibility)" : nil,
            alert: isKnown && granted == false
        ) {
            if granted == nil {
                Color.clear.frame(width: 34, height: 34)
            } else if granted == true {
                PermissionBadge(label: "Paste at cursor")
            } else {
                HStack(spacing: 6) {
                    ActionButton("Grant…") { permissions.requestPaste() }
                    IconButton(
                        systemName: "gearshape",
                        accessibilityLabel: "Open Accessibility Settings"
                    ) {
                        permissions.openAccessibilitySettings()
                    }
                    .help("Open System Settings")
                }
            }
        }
        .onDisappear { feedHolder.stop() }
    }
}

enum DeliveryMode: CaseIterable, Hashable {
    case pasteRestore
    case pasteKeep
    case copyOnly

    var label: String {
        switch self {
        case .pasteRestore: "Paste, restore clipboard"
        case .pasteKeep: "Paste, keep on clipboard"
        case .copyOnly: "Copy to clipboard only"
        }
    }

    var storage: (copy: Bool, paste: Bool, restore: Bool) {
        switch self {
        case .pasteRestore: (copy: false, paste: true, restore: true)
        case .pasteKeep: (copy: true, paste: true, restore: false)
        case .copyOnly: (copy: true, paste: false, restore: false)
        }
    }

    static func resolve(copy: Bool, paste: Bool, restore: Bool) -> DeliveryMode {
        guard paste else { return .copyOnly }
        return copy || !restore ? .pasteKeep : .pasteRestore
    }
}
