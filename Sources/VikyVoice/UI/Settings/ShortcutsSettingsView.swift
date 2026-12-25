import KeyboardShortcuts
import SwiftUI

struct ShortcutsSettingsView: MainWindowPage {
    static var pane: Pane { .shortcuts }

    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) var pageVisibility

    @AppStorage private var usesDictationKeys: Bool
    @State private var captureHints: [KeyboardShortcuts.Name: String] = [:]
    @State private var inheritedLabels: [KeyboardShortcuts.Name: String] = [:]
    @State private var activeRecorder: KeyboardShortcuts.Name?

    init(defaults: UserDefaults? = nil) {
        _usesDictationKeys = AppStorage(
            wrappedValue: SettingsDefaults.meetingUsesDictationShortcuts,
            SettingsKeys.meetingUsesDictationShortcuts,
            store: defaults
        )
        _inheritedLabels = State(initialValue: Self.readInheritedLabels())
    }

    func handlePageShown() {}

    var pageContent: some View {
        SettingsPane {
            SettingsSection {
                SettingsCard("Meetings") {
                    SettingRow("Recording controls") {
                        SegmentedControl(
                            options: [("Use dictation keys", true), ("Custom", false)],
                            selection: $usesDictationKeys
                        )
                    }
                    RowDivider()
                    shortcutRow("Start meeting", name: .startMeeting)
                    RowDivider()
                    meetingControl("Pause / resume meeting", action: .pauseMeeting)
                    RowDivider()
                    meetingControl("Stop & save meeting", action: .stopMeeting)
                    RowDivider()
                    meetingControl("Cancel meeting", action: .cancelMeeting)
                    RowDivider()
                    shortcutRow("Mute / unmute mic", name: .muteMeeting)
                }
                if usesDictationKeys {
                    HelperText(
                        "During meetings, the same keys pause, stop or cancel. Start and mic mute have their own keys."
                    )
                    .padding(.horizontal, 4)
                }
            }
            SettingsSection {
                SettingsCard("Dictation and app") {
                    shortcutRow("Start dictation", name: .dictate)
                    RowDivider()
                    shortcutRow("Pause / resume dictation", name: .toggleRecordingPause)
                    RowDivider()
                    shortcutRow("Mute / unmute mic", name: .muteRecording)
                    RowDivider()
                    shortcutRow("Stop dictation", name: .stopRecording)
                    RowDivider()
                    shortcutRow("Cancel dictation", name: .cancelDictation)
                    RowDivider()
                    shortcutRow("Pause / resume Viky", name: .togglePause)
                    RowDivider()
                    shortcutRow("Open Viky Voice", name: .openMainWindow)
                }
                HelperText("F-keys require standard function keys to be enabled in System Settings.")
                    .padding(.horizontal, 4)
            }
        }
        .onPageAppear(updateInheritedLabels)
        .onPageHidden {
            if !captureHints.isEmpty { captureHints.removeAll() }
            if activeRecorder != nil { activeRecorder = nil }
        }
        .onChange(of: usesDictationKeys) { _, _ in
            RecordingShortcuts.refreshRegistration()
        }
    }

    @ViewBuilder
    private func meetingControl(_ title: String, action: RecordingShortcuts.Action) -> some View {
        if usesDictationKeys {
            SettingRow(title) {
                let label = inheritedLabels[action.binding(usesDictationKeys: true)] ?? "Not set"
                Text(label)
                    .textRole(.mono)
                    .foregroundStyle(label == "Not set" ? .ink(.faint) : .ink(.label))
            }
        } else {
            shortcutRow(title, name: action.name)
        }
    }

    @ViewBuilder
    private func shortcutRow(_ title: String, name: KeyboardShortcuts.Name) -> some View {
        let hint = captureHints[name]
        SettingRow(title, compactBottom: hint != nil) {
            ShortcutRecorder(
                name: name,
                hint: Binding(get: { captureHints[name] }, set: { captureHints[name] = $0 }),
                activeName: $activeRecorder,
                onShortcutChanged: updateInheritedLabels
            )
        }
        if let hint {
            InlineStatus(Self.statusKind(for: hint), hint)
                .padding(.top, 2)
                .padding(.bottom, theme.metrics.rowVerticalPadding)
        }
    }

    static func statusKind(for hint: String) -> InlineStatusKind {
        if hint == ShortcutCaptureSession.systemHint || hint.hasPrefix("Bare key:") {
            return .warning
        }
        return .error
    }

    private static func readInheritedLabels() -> [KeyboardShortcuts.Name: String] {
        let names: [KeyboardShortcuts.Name] = [.toggleRecordingPause, .stopRecording, .cancelDictation]
        var updated: [KeyboardShortcuts.Name: String] = [:]
        for name in names {
            updated[name] = KeyboardShortcuts.getShortcut(for: name).map(KeyDisplay.label(for:))
        }
        return updated
    }

    private func updateInheritedLabels() {
        let updated = Self.readInheritedLabels()
        if inheritedLabels != updated {
            inheritedLabels = updated
        }
    }
}
