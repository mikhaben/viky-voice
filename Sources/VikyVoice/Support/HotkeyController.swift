import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    // Default ⌃⌥Space. NOT an F-key: on modern Macs the F-row sends media events (F5 =
    // system dictation) unless "Use F1, F2… as standard function keys" is enabled, so an
    // F-key default silently does nothing on most keyboards.
    static let dictate = Self("dictate", initial: .init(.space, modifiers: [.control, .option]))

    // Default ⌃⌥⎋. Whispering (the app this port is modeled on) defaults its own cancel shortcut
    // to ⌘. — deliberately not ported here: a *global* hotkey on ⌘. would intercept every other
    // app's own local Cmd+Period ("cancel"/"stop") system-wide for as long as viky-voice is running,
    // regardless of what our handler does with it. ⌃⌥ matches `.dictate`'s own no-collision default.
    static let cancelDictation = Self("cancelDictation", initial: .init(.escape, modifiers: [.control, .option]))

    // Deliberately unassigned — a power-user affordance the user opts into from Settings →
    // Shortcuts, not a default key binding.
    static let togglePause = Self("togglePause")
    static let toggleRecordingPause = Self("toggleRecordingPause")
    static let stopRecording = Self("stopRecording")
    static let muteRecording = Self("muteRecording")
    static let startMeeting = Self("startMeeting")
    static let toggleMeetingPause = Self("toggleMeetingPause")
    static let muteMeeting = Self("muteMeeting")
    static let stopMeeting = Self("stopMeeting")
    static let cancelMeeting = Self("cancelMeeting")
    // Deliberately unassigned — same rationale as `togglePause`.
    static let openMainWindow = Self("openMainWindow")

    static var vikyActions: [Self] {
        [
            .dictate, .toggleRecordingPause, .muteRecording, .stopRecording, .cancelDictation,
            .startMeeting, .toggleMeetingPause, .muteMeeting, .stopMeeting, .cancelMeeting,
            .togglePause, .openMainWindow,
        ]
    }
}

extension AppState {
    func toggleRecordingPause() {
        guard let take = activeTake else { return }
        if take.isPaused { resumeTake(take.id) } else { pauseTake(take.id) }
    }

    func stopRecordingFromShortcut() {
        if let take = activeTake { stopTake(take.id) }
    }

    func releaseHold(of id: UUID) {
        if pendingStartToken == id { pendingStartToken = nil } else { stopTake(id) }
    }
}

enum HotkeyMode: String, CaseIterable, Identifiable, Hashable {
    case hold, toggle, voiceActivated

    var id: Self { self }
    var label: String {
        switch self {
        case .hold: "Hold to record"
        case .toggle: "Toggle to record"
        case .voiceActivated: "Voice Activated"
        }
    }
}

/// Wraps the global "dictate" hotkey and its hold/toggle/voice-activated logic.
/// - Hold: start on key-down, stop on key-up; every other key-down until that key-up is ignored.
/// - Toggle: key-down starts or stops based on actual recording state; key-up is ignored.
/// - Voice Activated: key-down toggles a listening session on/off (`onToggleListening`); AppState's
///   own mic-level monitor decides when to actually start/stop each take. Key-up is ignored, same as
///   toggle.
///
/// Intent is derived from AppState's status (via `isRecording`), never a local bool: a
/// press that no-ops because the pipeline is busy must not flip hidden state, or the
/// next toggle press would stop nothing and the user would have to press twice.
@MainActor
final class HotkeyController {
    private let modeProvider: () -> HotkeyMode
    private let isRecording: () -> Bool
    private let onStart: () -> UUID?
    private let onStop: () -> Void
    private let onReleaseHold: (UUID) -> Void
    private let onToggleListening: () -> Void
    private let onCancel: () -> Void
    private let onTogglePause: () -> Void
    private let onOpenMainWindow: () -> Void
    private var heldTakeID: UUID?
    private var heldKeyCode: CGKeyCode?
    private var menuIsTracking = false
    private var menuObservers: [any NSObjectProtocol] = []
    private var holdReleaseTimer: Timer?
    /// Set by a hold-mode key-down and cleared by that hold's key-up. The held key's repeats arrive
    /// in between and are ignored — including after the take stopped on its own at its length limit,
    /// when recording is already over and a repeat would otherwise start a new take that the
    /// eventual key-up then stops.
    private(set) var isHoldingDictationKey = false

    init(
        modeProvider: @escaping () -> HotkeyMode, isRecording: @escaping () -> Bool,
        onStart: @escaping () -> UUID?, onStop: @escaping () -> Void,
        onReleaseHold: @escaping (UUID) -> Void,
        onToggleListening: @escaping () -> Void, onCancel: @escaping () -> Void,
        onTogglePause: @escaping () -> Void, onOpenMainWindow: @escaping () -> Void,
        onToggleRecordingPause: @escaping @MainActor () -> Void = {},
        onStopRecording: @escaping @MainActor () -> Void = {},
        registersShortcuts: Bool = true
    ) {
        self.modeProvider = modeProvider
        self.isRecording = isRecording
        self.onStart = onStart
        self.onStop = onStop
        self.onReleaseHold = onReleaseHold
        self.onToggleListening = onToggleListening
        self.onCancel = onCancel
        self.onTogglePause = onTogglePause
        self.onOpenMainWindow = onOpenMainWindow

        // A test drives `handleKeyDown`/`handleKeyUp` directly; registering would claim the user's
        // real global shortcuts from the test process.
        guard registersShortcuts else { return }
        RecordingShortcuts.configure(hotkeyController: self)
        RecordingShortcuts.registerScopedActions()
        RecordingShortcuts.registerShared(.toggleRecordingPause, dictation: onToggleRecordingPause)
        RecordingShortcuts.registerShared(.stopRecording, dictation: onStopRecording)
        KeyboardShortcuts.onKeyDown(for: .dictate) { [weak self] in
            let keyCode = KeyboardShortcuts.getShortcut(for: .dictate).flatMap { CGKeyCode(exactly: $0.carbonKeyCode) }
            self?.handleKeyDown(keyCode: keyCode)
        }
        KeyboardShortcuts.onKeyUp(for: .dictate) { [weak self] in
            self?.handleKeyUp()
        }
        RecordingShortcuts.registerShared(.cancelDictation) { [weak self] in
            self?.onCancel()
        }
        KeyboardShortcuts.onKeyDown(for: .togglePause) { [weak self] in
            Task { @MainActor in self?.onTogglePause() }
        }
        KeyboardShortcuts.onKeyDown(for: .openMainWindow) { [weak self] in
            Task { @MainActor in self?.onOpenMainWindow() }
        }
        let menuTrackingNotifications = [
            (NSMenu.didBeginTrackingNotification, true),
            (NSMenu.didEndTrackingNotification, false),
        ]
        for (notification, tracking) in menuTrackingNotifications {
            let observer = NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.menuIsTracking = tracking
                    if tracking { self?.watchHoldReleaseDuringMenu() }
                }
            }
            menuObservers.append(observer)
        }
    }

    isolated deinit {
        holdReleaseTimer?.invalidate()
        for observer in menuObservers { NotificationCenter.default.removeObserver(observer) }
    }

    func handleKeyDown(keyCode: CGKeyCode? = nil) {
        // Hold-mode key-repeats are suppressed BEFORE the log line: a held key repeats at ~12 Hz for
        // the whole take, and that flood would evict the rare decision-point entries (reject/disposal)
        // from the log's buffers. Toggle repeats still log — a toggle key-down always acts, and a
        // chatter double-fire there is exactly the event the log exists to catch.
        if isHoldingDictationKey { return }
        let mode = modeProvider()
        Log.event(.hotkey, .info, "hotkey.keyDown mode=\(mode.rawValue) isRecording=\(isRecording())")
        switch mode {
        case .hold:
            isHoldingDictationKey = true
            heldKeyCode = keyCode
            if !isRecording() { heldTakeID = onStart() }
            if menuIsTracking { watchHoldReleaseDuringMenu() }
        case .toggle:
            if isRecording() { onStop() } else { _ = onStart() }
        case .voiceActivated:
            onToggleListening()
        }
    }

    private func watchHoldReleaseDuringMenu() {
        guard heldKeyCode != nil, holdReleaseTimer == nil else { return }
        let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileHoldRelease { CGEventSource.keyState(.combinedSessionState, key: $0) }
            }
        }
        holdReleaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func reconcileHoldRelease(isKeyDown: (CGKeyCode) -> Bool) {
        guard let heldKeyCode, !isKeyDown(heldKeyCode) else { return }
        handleKeyUp()
    }

    func handleKeyUp() {
        isHoldingDictationKey = false
        heldKeyCode = nil
        holdReleaseTimer?.invalidate()
        holdReleaseTimer = nil
        guard let takeID = heldTakeID else { return }
        heldTakeID = nil
        Log.event(.hotkey, .info, "hotkey.keyUp mode=hold action=stop")
        onReleaseHold(takeID)
    }
}
