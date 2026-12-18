import AppKit
import SwiftUI

struct GeneralSettingsView: View {
    let appState: AppState
    @AppStorage(SettingsKeys.copyToClipboard) private var copyToClipboard = SettingsDefaults.copyToClipboard
    @AppStorage(SettingsKeys.pasteAtCursor) private var pasteAtCursor = SettingsDefaults.pasteAtCursor
    @AppStorage(SettingsKeys.pressEnterAfterPaste) private var pressEnterAfterPaste = SettingsDefaults
        .pressEnterAfterPaste
    @AppStorage(SettingsKeys.restoreClipboard) private var restoreClipboard = SettingsDefaults.restoreClipboard
    @AppStorage(SettingsKeys.pasteIntoOriginApp) private var pasteIntoOriginApp = SettingsDefaults.pasteIntoOriginApp
    @AppStorage(SettingsKeys.launchAtLogin) private var launchAtLogin = SettingsDefaults.launchAtLogin
    @AppStorage(SettingsKeys.widgetStyle) private var widgetStyle = SettingsDefaults.widgetStyle
    @AppStorage(SettingsKeys.widgetOverFullScreen) private var widgetOverFullScreen = SettingsDefaults
        .widgetOverFullScreen
    @AppStorage(SettingsKeys.widgetLiveTranscript) private var widgetLiveTranscript = SettingsDefaults
        .widgetLiveTranscript
    @AppStorage(SettingsKeys.soundsEnabled) private var soundsEnabled = SettingsDefaults.soundsEnabled
    @AppStorage(SettingsKeys.startSoundName) private var startSoundName = SettingsDefaults.startSoundName
    @AppStorage(SettingsKeys.stopSoundName) private var stopSoundName = SettingsDefaults.stopSoundName
    @AppStorage(SettingsKeys.completeSoundName) private var completeSoundName = SettingsDefaults.completeSoundName
    @State private var sounds = SystemSounds.available()
    // Debug mode is a developer-only switch: the toggle ships only in DEBUG builds. A release build
    // never exposes it, so a real user can't enable disk logging (the machinery still compiles in
    // and stays inert unless forced via `--test-states` / `VIKY_TEST_STATES=1`).
    #if DEBUG
        @AppStorage(SettingsKeys.debugModeEnabled) private var debugModeEnabled = SettingsDefaults.debugModeEnabled
    #endif

    private let permissions = PermissionsMonitor.shared

    var body: some View {
        SettingsPane {
            SettingsGroup("Permissions") {
                SettingsRow(
                    "Microphone",
                    subtitle: permissions.micGranted
                        ? "Granted — dictation can record"
                        : "Required to record your voice",
                    alert: !permissions.micGranted
                ) {
                    permissionControl(
                        granted: permissions.micGranted,
                        grant: { permissions.requestMic() },
                        openSettings: { permissions.openMicSettings() })
                }
                GlassDivider()
                SettingsRow(
                    "Paste at cursor",
                    subtitle: permissions.pasteGranted
                        ? "Granted — transcripts can be pasted into the focused app"
                        : "Required to paste transcripts (System Settings → Accessibility)",
                    alert: !permissions.pasteGranted
                ) {
                    permissionControl(
                        granted: permissions.pasteGranted,
                        grant: { permissions.requestPaste() },
                        openSettings: { permissions.openAccessibilitySettings() })
                }
                GlassDivider()
                SettingsRow("System Audio Recording", subtitle: PermissionsMonitor.systemAudioPermissionCopy) {
                    GlassButton("Open System Settings", action: { permissions.openSystemAudioSettings() })
                }
            }
            // Poll while this pane is visible: a permission granted in System Settings surfaces
            // within ~1.5s without needing the app to re-activate. SwiftUI cancels the task on
            // navigation away, so the poll stops when the pane isn't shown.
            .task {
                while !Task.isCancelled {
                    permissions.refresh()
                    try? await Task.sleep(for: .milliseconds(1500))
                }
            }
            SettingsGroup("Startup") {
                SettingsRow("Launch at login", subtitle: "Open Viky-voice automatically when you sign in") {
                    SettingsToggle(isOn: $launchAtLogin)
                }
                .onChange(of: launchAtLogin) { _, newValue in LoginItem.setEnabled(newValue) }
                GlassDivider()
                SettingsRow("Welcome tour", subtitle: "Replay the first-run setup walkthrough") {
                    GlassButton("Show") { OnboardingWindowController.shared.present() }
                }
            }
            SettingsGroup("Widget") {
                SettingsRow(
                    "Show over full-screen apps",
                    subtitle: "Keep the widget visible while the frontmost app is in full screen"
                ) {
                    SettingsToggle(isOn: $widgetOverFullScreen)
                }
                .onChange(of: widgetOverFullScreen) { _, _ in
                    StatusWidgetController.shared.refreshFullScreenBehavior()
                }
                GlassDivider()
                SettingsRow("Widget style", subtitle: "Choose the floating widget’s activity animation") {
                    PopupControl(options: WidgetStyle.allCases.map { ($0.label, $0) }, selection: $widgetStyle)
                }
                .onChange(of: widgetStyle) { _, _ in StatusWidgetController.shared.refreshStyle() }
                GlassDivider()
                SettingsRow(
                    "Live transcript",
                    subtitle:
                        "Show partial transcription in the widget while recording — streaming local models (Parakeet) only"
                ) {
                    SettingsToggle(isOn: $widgetLiveTranscript)
                }
            }
            SettingsGroup("Sounds") {
                SettingsRow("Enable sounds", subtitle: "Play a tone on start, stop, and delivery") {
                    SettingsToggle(isOn: $soundsEnabled)
                }
                GlassDivider()
                soundRow("Start", selection: $startSoundName)
                GlassDivider()
                soundRow("Stop", selection: $stopSoundName)
                GlassDivider()
                soundRow("Complete", selection: $completeSoundName)
            }
            .task { sounds = SystemSounds.available() }
            SettingsGroup("Delivery") {
                SettingsRow("Deliver transcript", subtitle: deliveryMode.subtitle) {
                    PopupControl(
                        options: DeliveryMode.allCases.map { ($0.label, $0) },
                        selection: deliveryModeBinding)
                }
                GlassDivider()
                SettingsRow("Press Enter after paste", subtitle: pressEnterSubtitle) {
                    SettingsToggle(isOn: $pressEnterAfterPaste)
                }
                .disabled(deliveryMode == .copyOnly)
                .opacity(deliveryMode == .copyOnly ? 0.5 : 1)
                GlassDivider()
                SettingsRow("Paste where dictation started", subtitle: pasteIntoOriginSubtitle) {
                    SettingsToggle(isOn: $pasteIntoOriginApp)
                }
                .disabled(deliveryMode == .copyOnly)
                .opacity(deliveryMode == .copyOnly ? 0.5 : 1)
            }
            // Heal the one legacy toggle combination the select can't express (copy AND paste both
            // off — nothing was delivered at all) into the copy-only mode the select displays for it.
            .onAppear {
                if !pasteAtCursor, !copyToClipboard { copyToClipboard = true }
            }
            StorageSettingsSection(store: appState.store)
            #if DEBUG
                SettingsGroup("Diagnostics") {
                    SettingsRow(
                        "Debug mode",
                        subtitle: "Write a detailed session log to disk for troubleshooting. "
                            + "Includes your dictated text — keep off unless you're diagnosing an issue."
                    ) {
                        SettingsToggle(isOn: $debugModeEnabled)
                    }
                    .onChange(of: debugModeEnabled) { _, on in DebugModeController.shared.setEnabled(on) }
                    GlassDivider()
                    SettingsRow("Debug logs", subtitle: "Open the folder of session logs in Finder") {
                        GlassButton("Open") { NSWorkspace.shared.open(DebugFileSink.logsDirectory) }
                    }
                }
            #endif
        }
    }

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

    private var pressEnterSubtitle: String {
        deliveryMode == .copyOnly
            ? "Not applied — nothing is pasted in copy-only mode"
            : "Submit automatically after pasting"
    }

    private func soundRow(_ label: String, selection: Binding<String>) -> some View {
        SettingsRow(label) {
            HStack(spacing: 4) {
                GhostIconButton(systemName: "play.fill") { SystemSounds.play(selection.wrappedValue) }
                PopupControl(options: sounds.map { ($0, $0) }, selection: selection)
            }
        }
        .disabled(!soundsEnabled)
        .opacity(soundsEnabled ? 1 : 0.5)
        .onChange(of: selection.wrappedValue) { _, name in SystemSounds.play(name) }
    }

    private var pasteIntoOriginSubtitle: String {
        deliveryMode == .copyOnly
            ? "Not applied — nothing is pasted in copy-only mode"
            : "Switch back to the app that was active when you started the take, then paste there"
    }
}

/// The three meaningful delivery behaviors expressed by the persisted `copyToClipboard` /
/// `pasteAtCursor` / `restoreClipboard` booleans, which remain the storage (and the `Paster`
/// contract). The settings pane presents them as one choice because most boolean combinations
/// were redundant or contradictory — restore was silently ignored whenever copy-to-clipboard
/// was on, and paste always writes the clipboard anyway.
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

    var subtitle: String {
        switch self {
        case .pasteRestore: "Pastes into the focused field, then puts the previous clipboard contents back"
        case .pasteKeep: "Pastes into the focused field and leaves the transcript on the clipboard"
        case .copyOnly: "No automatic paste — paste the transcript yourself with ⌘V"
        }
    }

    /// The canonical boolean triple written for this mode.
    var storage: (copy: Bool, paste: Bool, restore: Bool) {
        switch self {
        case .pasteRestore: (copy: false, paste: true, restore: true)
        case .pasteKeep: (copy: true, paste: true, restore: false)
        case .copyOnly: (copy: true, paste: false, restore: false)
        }
    }

    /// Maps any legacy boolean combination onto the mode that matches its actual `Paster` behavior:
    /// no paste → copy-only; paste with copy on (or restore off) kept the transcript; only
    /// paste + restore − copy actually restored.
    static func resolve(copy: Bool, paste: Bool, restore: Bool) -> DeliveryMode {
        guard paste else { return .copyOnly }
        return copy || !restore ? .pasteKeep : .pasteRestore
    }
}
