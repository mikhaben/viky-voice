import AppKit
import SwiftUI

struct RecordingSettingsView: MainWindowPage {
    static var pane: Pane { .recording }

    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) var pageVisibility

    let appState: AppState
    private let cardCenter: WidgetCardCenter
    private let microphoneStore: RecordingMicrophoneStore
    private let initialDevices: [MicrophoneDevice]?
    private let hooks: MainWindowPageHooks?

    @AppStorage private var inputDeviceID: String
    @AppStorage private var inputDeviceModelID: String
    @AppStorage private var keepBluetoothMicWarm: Bool
    @AppStorage private var hotkeyMode: HotkeyMode
    @AppStorage private var compressUploads: Bool

    @State private var devices: [MicrophoneDevice]
    @State private var snapshot: RecordingMicrophoneSnapshot
    @State private var hasLoadedDevices: Bool
    @State private var usesBluetooth: Bool
    @State private var feedHolder = PageDataFeedHolder<ErrorCardState?>()
    @State private var micFeedHolder = PageDataFeedHolder<RecordingMicrophoneSnapshot?>()
    @State private var deviceLoadGeneration: UInt64 = 0

    init(
        appState: AppState,
        defaults: UserDefaults? = nil,
        cardCenter: WidgetCardCenter = .shared,
        microphoneStore: RecordingMicrophoneStore = .shared,
        initialDevices: [MicrophoneDevice]? = nil,
        hooks: MainWindowPageHooks? = nil
    ) {
        self.appState = appState
        self.cardCenter = cardCenter
        self.microphoneStore = microphoneStore
        self.initialDevices = initialDevices
        self.hooks = hooks
        _inputDeviceID = AppStorage(
            wrappedValue: SettingsDefaults.inputDeviceID, SettingsKeys.inputDeviceID, store: defaults)
        _inputDeviceModelID = AppStorage(
            wrappedValue: SettingsDefaults.inputDeviceModelID,
            SettingsKeys.inputDeviceModelID,
            store: defaults
        )
        _keepBluetoothMicWarm = AppStorage(
            wrappedValue: SettingsDefaults.keepBluetoothMicWarm,
            SettingsKeys.keepBluetoothMicWarm,
            store: defaults
        )
        _hotkeyMode = AppStorage(wrappedValue: SettingsDefaults.hotkeyMode, SettingsKeys.hotkeyMode, store: defaults)
        _compressUploads = AppStorage(
            wrappedValue: SettingsDefaults.compressUploads,
            SettingsKeys.compressUploads,
            store: defaults
        )
        let storeDefaults = defaults ?? SettingsPreferences.defaults
        let currentDeviceID = storeDefaults.string(forKey: SettingsKeys.inputDeviceID) ?? SettingsDefaults.inputDeviceID
        let currentModelID =
            storeDefaults.string(forKey: SettingsKeys.inputDeviceModelID) ?? SettingsDefaults.inputDeviceModelID
        if let initialDevices {
            _devices = State(initialValue: initialDevices)
            _snapshot = State(initialValue: .empty)
            _hasLoadedDevices = State(initialValue: true)
            _usesBluetooth = State(initialValue: false)
        } else if let cached = RecordingMicrophoneCache.cachedSnapshot() {
            _devices = State(initialValue: cached.devices)
            _snapshot = State(initialValue: cached)
            _hasLoadedDevices = State(initialValue: true)
            _usesBluetooth = State(
                initialValue: cached.usesBluetooth(pinnedID: currentDeviceID, pinnedModelID: currentModelID))
        } else {
            _devices = State(initialValue: [])
            _snapshot = State(initialValue: .empty)
            _hasLoadedDevices = State(initialValue: false)
            _usesBluetooth = State(initialValue: false)
        }
    }

    private var selectionState: MicrophoneSelectionState {
        guard hasLoadedDevices else { return .systemDefault }
        return MicrophoneSelectionState.resolve(
            pinnedID: inputDeviceID,
            pinnedModelID: inputDeviceModelID,
            devices: devices
        )
    }

    private var pickerOptions: [(String, String)] {
        var options: [(String, String)] = [("System Default", "")]
        if !hasLoadedDevices, !inputDeviceID.isEmpty {
            options.append((inputDeviceID, inputDeviceID))
            return options
        }
        if case .disconnected(let pinnedID) = selectionState {
            options.append(("Unavailable pinned microphone", pinnedID))
        }
        options.append(contentsOf: devices.map { ($0.name, $0.id) })
        return options
    }

    private var pickerSelection: Binding<String> {
        Binding(
            get: {
                if case .rebound(let device) = selectionState {
                    return device.id
                }
                return inputDeviceID
            },
            set: { newValue in
                inputDeviceID = newValue
            }
        )
    }

    private var microphoneHint: String {
        guard usesBluetooth else { return "Device used to record dictation" }
        return "Bluetooth can delay the first word. Try a built-in or wired mic while listening on headphones."
    }

    private func hasMicrophoneBanner(activeError: ErrorCardState?) -> Bool {
        if activeError != nil { return true }
        switch selectionState {
        case .disconnected, .rebound: return true
        case .systemDefault, .connected: return false
        }
    }

    private func applySnapshot(_ updated: RecordingMicrophoneSnapshot) {
        if snapshot != updated { snapshot = updated }
        if devices != updated.devices { devices = updated.devices }
        if !hasLoadedDevices { hasLoadedDevices = true }
        let bt = updated.usesBluetooth(pinnedID: inputDeviceID, pinnedModelID: inputDeviceModelID)
        if usesBluetooth != bt { usesBluetooth = bt }
        if inputDeviceModelID.isEmpty, let current = updated.devices.first(where: { $0.id == inputDeviceID }) {
            inputDeviceModelID = current.modelID
        }
    }

    private func refreshTransportFromSnapshot() {
        let bt = snapshot.usesBluetooth(pinnedID: inputDeviceID, pinnedModelID: inputDeviceModelID)
        if usesBluetooth != bt { usesBluetooth = bt }
    }

    func handlePageShown() {}

    private func loadDevices(forceRefresh: Bool) async {
        deviceLoadGeneration &+= 1
        let activeGeneration = deviceLoadGeneration
        if let initialDevices {
            guard !Task.isCancelled, deviceLoadGeneration == activeGeneration, pageVisibility?.isShown ?? true else {
                return
            }
            if devices != initialDevices { devices = initialDevices }
            if !hasLoadedDevices { hasLoadedDevices = true }
            if inputDeviceModelID.isEmpty, let current = initialDevices.first(where: { $0.id == inputDeviceID }) {
                inputDeviceModelID = current.modelID
            }
            return
        }
        if let deviceLoader = hooks?.recordingDeviceLoader {
            let loaded = await Task.detached(priority: .userInitiated) { deviceLoader() }.value
            guard !Task.isCancelled, deviceLoadGeneration == activeGeneration, pageVisibility?.isShown ?? true else {
                return
            }
            if devices != loaded { devices = loaded }
            if !hasLoadedDevices { hasLoadedDevices = true }
            if inputDeviceModelID.isEmpty, let current = loaded.first(where: { $0.id == inputDeviceID }) {
                inputDeviceModelID = current.modelID
            }
            return
        }
        let loaded = await RecordingMicrophoneCache.load(forceRefresh: forceRefresh)
        guard !Task.isCancelled, deviceLoadGeneration == activeGeneration, pageVisibility?.isShown ?? true else {
            return
        }
        applySnapshot(loaded)
    }

    private func readActiveError() -> ErrorCardState? {
        guard let card = cardCenter.errorCard, card.pane == .recording else { return nil }
        return card
    }

    var pageContent: some View {
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .recording,
            hooks: hooks,
            read: readActiveError
        )
        let activeRecordingError = feed.value
        let storeSnapshot = micFeedHolder.resolve(
            visibility: pageVisibility,
            read: { microphoneStore.snapshot }
        ).value
        return SettingsPane {
            SettingsCard("Input") {
                SettingRow(
                    "Microphone",
                    subtitle: microphoneHint,
                    compactBottom: hasMicrophoneBanner(activeError: activeRecordingError)
                ) {
                    SelectControl(options: pickerOptions, selection: pickerSelection)
                }
                if let card = activeRecordingError {
                    let message = card.detail.map { "\(card.title) — \($0)" } ?? card.title
                    InlineStatus(.error, message, actionTitle: "Dismiss") {
                        cardCenter.dismissError(card.id)
                    }
                    .padding(.top, 2)
                    .padding(.bottom, selectionState == .systemDefault ? theme.metrics.rowVerticalPadding : 6)
                }
                switch selectionState {
                case .disconnected:
                    InlineStatus(
                        .warning,
                        "Pinned microphone isn't connected — System Default will be used until it returns.",
                        actionTitle: "Use System Default"
                    ) {
                        inputDeviceID = ""
                        inputDeviceModelID = ""
                    }
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
                case .rebound(let device):
                    InlineStatus(
                        .info,
                        "Pinned microphone reconnected as \(device.name) and will be used automatically."
                    )
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
                case .systemDefault, .connected:
                    EmptyView()
                }
                RowDivider()
                SettingRow(
                    "Keep Bluetooth mic warm",
                    subtitle:
                        "For faster repeat dictation, the mic can stay active for up to 20 seconds after Stop. "
                        + "Playback quality may drop. Viky discards idle audio without saving or sending it."
                ) {
                    ThemeToggle(isOn: $keepBluetoothMicWarm)
                }
            }
            SettingsCard("Hotkey") {
                SettingRow(
                    "Mode",
                    subtitle: "How the shortcut controls recording — hold, toggle, or hands-free voice detection"
                ) {
                    SelectControl(
                        options: HotkeyMode.allCases.map { ($0.label, $0) },
                        selection: $hotkeyMode
                    )
                }
            }
            SettingsCard("Upload") {
                SettingRow(
                    "Compress before upload",
                    subtitle: "Re-encode to a smaller file before sending to a cloud transcription provider"
                ) {
                    ThemeToggle(isOn: $compressUploads)
                }
            }
        }
        .pageTask {
            await loadDevices(forceRefresh: true)
        }
        .onPageHidden {
            deviceLoadGeneration &+= 1
        }
        .onChange(of: storeSnapshot) { _, updated in
            guard pageVisibility?.isShown ?? true,
                initialDevices == nil,
                hooks?.recordingDeviceLoader == nil,
                let updated
            else { return }
            applySnapshot(updated)
        }
        .onDisappear {
            deviceLoadGeneration &+= 1
            feedHolder.stop()
            micFeedHolder.stop()
        }
        .onChange(of: inputDeviceID) { _, newValue in
            inputDeviceModelID = devices.first(where: { $0.id == newValue })?.modelID ?? ""
            if initialDevices == nil {
                refreshTransportFromSnapshot()
                appState.restartListening()
            }
        }
        .onChange(of: hotkeyMode) { _, mode in
            if initialDevices == nil {
                appState.hotkeyModeDidChange(to: mode)
            }
        }
    }
}
