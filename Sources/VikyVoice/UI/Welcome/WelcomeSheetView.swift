import KeyboardShortcuts
import SwiftUI

struct WelcomeSheetView: View {
    @Bindable var model: WelcomeModel
    let sheet: WelcomeModel.Sheet

    var body: some View {
        Group {
            switch sheet {
            case .shortcut: WelcomeShortcutSheet(model: model)
            case .cloud: WelcomeCloudSheet(model: model, cloud: model.cloud)
            }
        }
        .padding(28)
        .frame(width: 440)
        .environment(\.stageUnit, 1)
        .stageCard(radius: 30)
    }
}

private struct WelcomeSheetTitle: View {
    @Environment(\.stage) private var stage
    let text: String

    var body: some View {
        Text(text).stageText(.chatHeader).foregroundStyle(stage[.cardInk]).accessibilityAddTraits(.isHeader)
    }
}

private struct WelcomeShortcutSheet: View {
    @AppStorage(SettingsKeys.hotkeyMode) private var hotkeyMode = SettingsDefaults.hotkeyMode
    let model: WelcomeModel
    @State private var hint: String?
    @State private var activeRecorder: KeyboardShortcuts.Name?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            WelcomeSheetTitle(text: "Your dictation keys")
            ShortcutRecorder(name: .dictate, hint: $hint, activeName: $activeRecorder)
            if let hint { InlineStatus(ShortcutsSettingsView.statusKind(for: hint), hint) }
            SegmentedControl(
                options: [
                    ("Hold", HotkeyMode.hold), ("Press", .toggle), ("Just talk", .voiceActivated),
                ],
                selection: $hotkeyMode, idPrefix: "mode")
            HelperText(blurb)
            ActionButton("Done", role: .primary) { model.sheet = nil }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .onChange(of: hotkeyMode) { _, mode in model.appState.hotkeyModeDidChange(to: mode) }
    }

    private var blurb: String {
        switch hotkeyMode {
        case .hold: "Hold the keys while you speak, then let go."
        case .toggle: "Press once to start and again to stop."
        case .voiceActivated: "Press once. Then Viky starts whenever it hears your voice."
        }
    }
}

private struct WelcomeCloudSheet: View {
    let model: WelcomeModel
    @Bindable var cloud: CloudKeySetup

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WelcomeSheetTitle(text: "Use a cloud provider")
            HelperText("Your audio goes to the provider you choose.")
            SelectControl(options: CloudKeySetup.providers.map { ($0.label, $0) }, selection: $cloud.provider)
            EntryField(
                placeholder: "API key", text: $cloud.key, isSecure: true, leadingIcon: "key", onCommit: save)
            if let problem = cloud.problem { InlineStatus(.error, problem) }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                ActionButton("Cancel") { model.sheet = nil }
                ActionButton(cloud.isVerifying ? "Checking…" : "Save", role: .primary, action: save)
                    .disabled(cloud.trimmedKey.isEmpty)
            }
        }
        .disabled(cloud.isVerifying)
    }

    private func save() {
        Task { await model.saveCloudKey() }
    }
}
