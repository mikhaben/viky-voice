import KeyboardShortcuts
import SwiftUI

struct ShortcutsSettingsView: View {
    @AppStorage(SettingsKeys.meetingUsesDictationShortcuts) private var usesDictationKeys = SettingsDefaults
        .meetingUsesDictationShortcuts
    @State private var captureHints: [KeyboardShortcuts.Name: String] = [:]
    @State private var inheritedLabels: [KeyboardShortcuts.Name: String] = [:]
    @State private var activeRecorder: KeyboardShortcuts.Name?

    var body: some View {
        SettingsPane {
            SettingsSection {
                SettingsGroup("Meetings") {
                    SettingsRow("Recording controls") {
                        Picker("Recording controls", selection: $usesDictationKeys) {
                            Text("Use dictation keys").tag(true)
                            Text("Custom").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    GlassDivider()
                    shortcutRow("Start meeting", name: .startMeeting)
                    GlassDivider()
                    meetingControl("Pause / resume meeting", action: .pauseMeeting)
                    GlassDivider()
                    meetingControl("Stop & save meeting", action: .stopMeeting)
                    GlassDivider()
                    meetingControl("Cancel meeting", action: .cancelMeeting)
                    GlassDivider()
                    shortcutRow("Mute / unmute mic", name: .muteMeeting)
                }
                if usesDictationKeys {
                    Footnote(
                        "During meetings, the same keys pause, stop or cancel. Start and mic mute have their own keys.")
                }
            }
            SettingsSection {
                SettingsGroup("Dictation and app") {
                    shortcutRow("Start dictation", name: .dictate)
                    GlassDivider()
                    shortcutRow("Pause / resume dictation", name: .toggleRecordingPause)
                    GlassDivider()
                    shortcutRow("Mute / unmute mic", name: .muteRecording)
                    GlassDivider()
                    shortcutRow("Stop dictation", name: .stopRecording)
                    GlassDivider()
                    shortcutRow("Cancel dictation", name: .cancelDictation)
                    GlassDivider()
                    shortcutRow("Pause / resume Viky", name: .togglePause)
                    GlassDivider()
                    shortcutRow("Open Viky Voice", name: .openMainWindow)
                }
                Footnote("F-keys require standard function keys to be enabled in System Settings.")
            }
        }
        .onAppear(perform: updateInheritedLabels)
        .onChange(of: usesDictationKeys) { _, _ in
            RecordingShortcuts.refreshRegistration()
        }
    }

    @ViewBuilder
    private func meetingControl(_ title: String, action: RecordingShortcuts.Action) -> some View {
        if usesDictationKeys {
            SettingsRow(title) {
                Text(inheritedLabels[action.binding(usesDictationKeys: true)] ?? "Not set")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.csLabel)
            }
        } else {
            shortcutRow(title, name: action.name)
        }
    }

    @ViewBuilder
    private func shortcutRow(_ title: String, name: KeyboardShortcuts.Name) -> some View {
        SettingsRow(title) {
            ShortcutRecorder(
                name: name,
                hint: Binding(get: { captureHints[name] }, set: { captureHints[name] = $0 }),
                activeName: $activeRecorder,
                onShortcutChanged: updateInheritedLabels)
        }
        if let hint = captureHints[name] {
            AlertHint(text: hint)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
        }
    }

    private func updateInheritedLabels() {
        let names: [KeyboardShortcuts.Name] = [.toggleRecordingPause, .stopRecording, .cancelDictation]
        for name in names {
            inheritedLabels[name] = KeyboardShortcuts.getShortcut(for: name).map(KeyDisplay.label(for:))
        }
    }
}
