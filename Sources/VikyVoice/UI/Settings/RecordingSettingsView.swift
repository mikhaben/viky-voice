import AVFoundation
import AppKit
import SwiftUI

struct RecordingSettingsView: View {
    let appState: AppState
    @AppStorage(SettingsKeys.inputDeviceID) private var inputDeviceID = SettingsDefaults.inputDeviceID
    @AppStorage(SettingsKeys.inputDeviceModelID) private var inputDeviceModelID = SettingsDefaults.inputDeviceModelID
    @AppStorage(SettingsKeys.keepBluetoothMicWarm) private var keepBluetoothMicWarm =
        SettingsDefaults.keepBluetoothMicWarm
    @AppStorage(SettingsKeys.hotkeyMode) private var hotkeyMode: HotkeyMode = SettingsDefaults.hotkeyMode
    @AppStorage(SettingsKeys.compressUploads) private var compressUploads = SettingsDefaults.compressUploads
    @State private var devices: [MicrophoneDevice] = []
    @State private var usesBluetooth = false

    private var microphoneHint: String {
        guard usesBluetooth else { return "Device used to record dictation" }
        return "Bluetooth can delay the first word. Try a built-in or wired mic while listening on headphones."
    }

    private func refreshTransport() {
        let selected = MicrophoneCatalog.device(for: inputDeviceID, modelID: inputDeviceModelID)
        usesBluetooth = selected.map { MicrophoneCatalog.isBluetooth(uniqueID: $0.uniqueID) } ?? false
    }

    var body: some View {
        SettingsPane {
            SettingsGroup("Input") {
                SettingsRow("Microphone", subtitle: microphoneHint) {
                    PopupControl(
                        options: [("System Default", "")] + devices.map { ($0.name, $0.id) },
                        selection: $inputDeviceID)
                }
                SettingsRow(
                    "Keep Bluetooth mic warm",
                    subtitle: "For faster repeat dictation, the mic can stay active for up to 20 seconds after Stop. "
                        + "Playback quality may drop. Viky discards idle audio without saving or sending it."
                ) {
                    SettingsToggle(isOn: $keepBluetoothMicWarm)
                }
            }
            SettingsGroup("Hotkey") {
                SettingsRow(
                    "Mode",
                    subtitle: "How the shortcut controls recording — hold, toggle, or hands-free voice detection"
                ) {
                    PopupControl(
                        options: HotkeyMode.allCases.map { ($0.label, $0) },
                        selection: $hotkeyMode)
                }
            }
            SettingsGroup("Upload") {
                SettingsRow(
                    "Compress before upload",
                    subtitle: "Re-encode to a smaller file before sending to a cloud transcription provider"
                ) {
                    SettingsToggle(isOn: $compressUploads)
                }
            }
        }
        .task {
            devices = MicrophoneCatalog.availableDevices()
            refreshTransport()
            // Backfills a pin saved before `inputDeviceModelID` existed — otherwise it stays empty
            // forever (`.onChange` below only fires on a new pick) and that mic can never rebind.
            if inputDeviceModelID.isEmpty, let current = devices.first(where: { $0.id == inputDeviceID }) {
                inputDeviceModelID = current.modelID
            }
        }
        // Live-refresh the picker on connect/disconnect: the settings window is a reused singleton
        // (`orderOut`, never closed), so this view can stay mounted for the app's lifetime and the
        // one-shot `.task` load above would otherwise be the only enumeration it ever does.
        .task { await refreshDevices(on: AVCaptureDevice.wasConnectedNotification) }
        .task { await refreshDevices(on: AVCaptureDevice.wasDisconnectedNotification) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshTransport()
        }
        // Persists the model UID alongside the chosen device's unique ID, so the capture session can rebind
        // to a mic that reconnects under a new unique ID (a different USB port, a Bluetooth re-pair)
        // instead of silently falling back to the system default.
        .onChange(of: inputDeviceID) { _, newValue in
            inputDeviceModelID = devices.first(where: { $0.id == newValue })?.modelID ?? ""
            refreshTransport()
            // An armed Voice Activated session pins its mic at start; re-arm so the pick takes
            // effect immediately instead of stranding it on the old device until a manual toggle.
            appState.restartListening()
        }
        .onChange(of: hotkeyMode) { _, mode in appState.hotkeyModeDidChange(to: mode) }
    }

    @MainActor
    private func refreshDevices(on name: Notification.Name) async {
        for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
            devices = MicrophoneCatalog.availableDevices()
            refreshTransport()
        }
    }
}
