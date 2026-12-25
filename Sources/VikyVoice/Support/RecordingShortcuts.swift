import AppKit
import KeyboardShortcuts

@MainActor
enum RecordingShortcuts {
    enum Action: Equatable {
        case startRecording, startMeeting, pauseRecording, pauseMeeting, muteRecording, muteMeeting
        case stopRecording, stopMeeting, cancelRecording, cancelMeeting, pauseViky

        var name: KeyboardShortcuts.Name {
            switch self {
            case .startRecording: .dictate
            case .startMeeting: .startMeeting
            case .pauseRecording: .toggleRecordingPause
            case .pauseMeeting: .toggleMeetingPause
            case .muteRecording: .muteRecording
            case .muteMeeting: .muteMeeting
            case .stopRecording: .stopRecording
            case .stopMeeting: .stopMeeting
            case .cancelRecording: .cancelDictation
            case .cancelMeeting: .cancelMeeting
            case .pauseViky: .togglePause
            }
        }

        func binding(usesDictationKeys: Bool) -> KeyboardShortcuts.Name {
            guard usesDictationKeys else { return name }
            switch self {
            case .pauseMeeting: return .toggleRecordingPause
            case .stopMeeting: return .stopRecording
            case .cancelMeeting: return .cancelDictation
            default: return name
            }
        }
    }

    private static let meetingControls: [Action] = [.pauseMeeting, .muteMeeting, .stopMeeting, .cancelMeeting]
    private static let scopedActions: [Action] = meetingControls + [.muteRecording]
    private static weak var appState: AppState?
    private static weak var hotkeyController: HotkeyController?
    private static var scopedPresses: [KeyboardShortcuts.Name: UUID] = [:]
    private static var heldSharedNames: Set<KeyboardShortcuts.Name> = []
    private static var discardPromptID: UUID?
    private static var captureName: KeyboardShortcuts.Name?
    private static var enabledBeforeCapture = true
    private static var menuSuspendedNames: Set<KeyboardShortcuts.Name> = []

    static var canSuspendForCapture: Bool { hotkeyController?.isHoldingDictationKey != true }
    static var hasConfiguredShortcuts: Bool { hotkeyController != nil }

    private static var usesDictationKeys: Bool {
        UserDefaults.standard.setting(
            SettingsKeys.meetingUsesDictationShortcuts, default: SettingsDefaults.meetingUsesDictationShortcuts)
    }

    static func configure(appState: AppState) {
        Self.appState = appState
        refreshRegistration()
        observeRecurring(owner: appState) { appState in
            _ = appState.activeTake?.id
            _ = appState.meetingCoordinator?.canControlRecording
            _ = appState.meetingCoordinator?.canStop
            _ = appState.meetingCoordinator?.canRequestRecording
            _ = appState.isPaused
        } onChange: { _ in
            refreshRegistration()
        }
    }

    static func configure(hotkeyController: HotkeyController) {
        Self.hotkeyController = hotkeyController
    }

    static func registerScopedActions() {
        KeyboardShortcuts.onKeyUp(for: .startMeeting) { startMeeting() }
        for action in scopedActions {
            let name = action.name
            KeyboardShortcuts.onKeyDown(for: name) {
                if scopedPresses[name] == nil { scopedPresses[name] = captureID(for: action) }
            }
            KeyboardShortcuts.onKeyUp(for: name) {
                guard let id = scopedPresses.removeValue(forKey: name), captureID(for: action) == id else { return }
                perform(action, id: id)
            }
        }
    }

    static func registerShared(_ name: KeyboardShortcuts.Name, dictation: @escaping @MainActor () -> Void) {
        KeyboardShortcuts.onKeyDown(for: name) {
            guard heldSharedNames.insert(name).inserted else { return }
            performShared(name, dictation: dictation)
        }
        KeyboardShortcuts.onKeyUp(for: name) {
            heldSharedNames.remove(name)
        }
    }

    static func refreshRegistration() {
        guard let appState else { return }
        if !menuSuspendedNames.contains(.startMeeting) {
            if appState.meetingCoordinator?.canRequestRecording == true, !appState.isPaused {
                KeyboardShortcuts.enable(.startMeeting)
            } else {
                KeyboardShortcuts.disable(.startMeeting)
            }
        }
        for action in scopedActions where !menuSuspendedNames.contains(action.name) {
            let id = captureID(for: action)
            if scopedPresses[action.name] != id { scopedPresses[action.name] = nil }
            if id != nil {
                KeyboardShortcuts.enable(action.name)
            } else {
                KeyboardShortcuts.disable(action.name)
            }
        }
    }

    static func suspendForMenu(_ names: [KeyboardShortcuts.Name]) {
        let suspended = names.filter { $0 != .dictate || canSuspendForCapture }
        menuSuspendedNames.formUnion(suspended)
        heldSharedNames.subtract(suspended)
        for name in suspended { scopedPresses[name] = nil }
        KeyboardShortcuts.disable(suspended)
    }

    static func resumeAfterMenu() {
        KeyboardShortcuts.enable(Array(menuSuspendedNames))
        menuSuspendedNames.removeAll()
        refreshRegistration()
    }

    static func suspendForCapture(_ name: KeyboardShortcuts.Name) {
        if captureName == nil { enabledBeforeCapture = KeyboardShortcuts.isEnabled }
        captureName = name
        scopedPresses.removeAll()
        heldSharedNames.removeAll()
        KeyboardShortcuts.isEnabled = false
    }

    static func resumeAfterCapture(_ name: KeyboardShortcuts.Name) {
        guard captureName == name else { return }
        captureName = nil
        KeyboardShortcuts.isEnabled = enabledBeforeCapture
    }

    static func isRegisteredAfterCapture(_ name: KeyboardShortcuts.Name) -> Bool {
        guard requiresModifierForOrdinaryKey(name), !menuSuspendedNames.contains(name) else {
            return KeyboardShortcuts.isEnabled(for: name)
        }
        KeyboardShortcuts.enable(name)
        defer { refreshRegistration() }
        return KeyboardShortcuts.isEnabled(for: name)
    }

    static func shortcut(_ action: Action) -> KeyboardShortcuts.Shortcut? {
        if let shortcut = KeyboardShortcuts.getShortcut(for: action.binding(usesDictationKeys: usesDictationKeys)) {
            return shortcut
        }
        let mode = UserDefaults.standard.setting(SettingsKeys.hotkeyMode, default: SettingsDefaults.hotkeyMode.rawValue)
        guard action == .stopRecording, mode == HotkeyMode.toggle.rawValue else { return nil }
        return KeyboardShortcuts.getShortcut(for: .dictate)
    }

    static func hint(_ action: Action) -> String? {
        shortcut(action).map(KeyDisplay.label(for:))
    }

    static func requiresModifierForOrdinaryKey(_ name: KeyboardShortcuts.Name) -> Bool {
        name == .startMeeting || scopedActions.contains { $0.name == name }
    }

    static func meetingAction(
        for name: KeyboardShortcuts.Name, usesDictationKeys: Bool, canControl: Bool, canStop: Bool
    ) -> Action? {
        meetingControls.first { action in
            action.binding(usesDictationKeys: usesDictationKeys) == name
                && (action == .stopMeeting || action == .cancelMeeting ? canStop : canControl)
        }
    }

    private static func startMeeting() {
        guard let appState, !appState.isPaused else { return }
        WindowManager.shared.startMeetingRecording(appState.meetingCoordinator)
    }

    private static func performShared(_ name: KeyboardShortcuts.Name, dictation: @MainActor () -> Void) {
        if let coordinator = appState?.meetingCoordinator, coordinator.canStop, let id = coordinator.activeEntry?.id {
            if let action = meetingAction(
                for: name, usesDictationKeys: usesDictationKeys, canControl: coordinator.canControlRecording,
                canStop: coordinator.canStop)
            {
                perform(action, id: id)
            }
        } else if appState?.isMeetingCaptureLeased != true {
            dictation()
        }
    }

    static func confirmDiscard(_ coordinator: MeetingCoordinator, id: UUID) {
        guard discardPromptID == nil, coordinator.activeEntry?.id == id, coordinator.canStop else { return }
        discardPromptID = id
        Task { @MainActor [weak coordinator] in
            defer { discardPromptID = nil }
            guard let coordinator, coordinator.activeEntry?.id == id, coordinator.canStop else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Discard recording?"
            alert.informativeText = "The current meeting and both captured tracks will be deleted."
            alert.addButton(withTitle: "Keep recording").keyEquivalent = "\u{1B}"
            alert.addButton(withTitle: "Discard recording").keyEquivalent = ""
            NSApp.activate()
            guard alert.runModal() == .alertSecondButtonReturn,
                coordinator.activeEntry?.id == id, coordinator.canStop
            else { return }
            await coordinator.discardRecording()
        }
    }

    private static func captureID(for action: Action) -> UUID? {
        if action == .muteRecording { return appState?.activeTake?.id }
        guard let coordinator = appState?.meetingCoordinator,
            meetingAction(
                for: action.name, usesDictationKeys: usesDictationKeys, canControl: coordinator.canControlRecording,
                canStop: coordinator.canStop) == action
        else { return nil }
        return coordinator.activeEntry?.id
    }

    private static func perform(_ action: Action, id: UUID) {
        if action == .muteRecording {
            guard appState?.activeTake?.id == id else { return }
            appState?.toggleRecordingMicMute()
            return
        }
        guard let coordinator = appState?.meetingCoordinator, coordinator.activeEntry?.id == id else { return }
        switch action {
        case .pauseMeeting: coordinator.toggleRecordingPause()
        case .muteMeeting: coordinator.toggleMicrophoneMute()
        case .stopMeeting: Task { await coordinator.stopRecording(id) }
        case .cancelMeeting: confirmDiscard(coordinator, id: id)
        default: break
        }
    }
}
