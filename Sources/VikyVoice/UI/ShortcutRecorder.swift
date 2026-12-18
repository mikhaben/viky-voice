import AppKit
import Carbon.HIToolbox
import Combine
import KeyboardShortcuts
import SwiftUI

/// The arm/disarm half of `ShortcutRecorder`, lifted out of the view so the global-hotkey
/// suspension it performs has a home that can be unit-tested — SwiftUI's `@State` and its
/// notification wiring cannot be driven from a test.
@MainActor
final class ShortcutCaptureSession {
    /// Shown when a captured combination was stored but never registered. `KeyboardShortcuts`
    /// swallows Carbon registration failure by design (`hotKey?.onRegistrationFailed`), so the
    /// only evidence is that the name did not come back enabled.
    static let conflictHint = "That combination is already taken by another app — pick a different one."
    /// Pre-warning for a combination macOS itself owns — it registers, then never fires.
    static let systemHint = "macOS already uses that combination — it may never reach Viky Voice."
    static let heldDictationHint = "Release the dictation shortcut before changing shortcuts."

    static func conflict(
        _ shortcut: KeyboardShortcuts.Shortcut, for name: KeyboardShortcuts.Name,
        assigned: @MainActor (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = KeyboardShortcuts.getShortcut(
            for:)
    ) -> String? {
        guard KeyboardShortcuts.Name.vikyActions.contains(where: { $0 != name && assigned($0) == shortcut }) else {
            return nil
        }
        return "Another Viky action uses this shortcut. Clear it there first or choose a different shortcut."
    }

    let name: KeyboardShortcuts.Name
    private let suspend: @MainActor (KeyboardShortcuts.Name) -> Void
    private let resume: @MainActor (KeyboardShortcuts.Name) -> Void
    private let isRegistered: @MainActor (KeyboardShortcuts.Name) -> Bool
    private let canSuspend: @MainActor () -> Bool
    private weak var armedWindow: NSWindow?

    private(set) var isArmed = false

    init(
        name: KeyboardShortcuts.Name,
        suspend: @escaping @MainActor (KeyboardShortcuts.Name) -> Void = RecordingShortcuts.suspendForCapture,
        resume: @escaping @MainActor (KeyboardShortcuts.Name) -> Void = RecordingShortcuts.resumeAfterCapture,
        isRegistered: @escaping @MainActor (KeyboardShortcuts.Name) -> Bool = RecordingShortcuts
            .isRegisteredAfterCapture,
        canSuspend: @escaping @MainActor () -> Bool = { RecordingShortcuts.canSuspendForCapture }
    ) {
        self.name = name
        self.suspend = suspend
        self.resume = resume
        self.isRegistered = isRegistered
        self.canSuspend = canSuspend
    }

    /// `window` is the one hosting the chip, remembered so a *sibling* window resigning key
    /// doesn't cancel this capture.
    @discardableResult
    func arm(in window: NSWindow? = nil) -> Bool {
        if isArmed { return true }
        guard canSuspend() else { return false }
        isArmed = true
        armedWindow = window
        suspend(name)
        return true
    }

    func disarm() {
        guard isArmed else { return }
        isArmed = false
        armedWindow = nil
        resume(name)
    }

    /// The app lost focus while armed: no key press can reach the local monitor any more, so
    /// abandon the capture and put the global hotkey back.
    func resignActive() {
        disarm()
    }

    /// A window resigned key. Only the window the capture was armed in counts; when the capture
    /// was armed without one, any resign-key disarms (fail safe — a live hotkey beats a stranded
    /// capture).
    func resignKey(of window: NSWindow?) {
        guard isArmed, armedWindow == nil || window === armedWindow else { return }
        disarm()
    }

    /// Call after storing a shortcut and re-enabling the name.
    func registrationHint() -> String? {
        isRegistered(name) ? nil : Self.conflictHint
    }

    /// What the trailing button on a chip should do. A `Name` that declares an `initialShortcut`
    /// must offer Reset, never Clear: `setShortcut(nil, for:)` takes the library's
    /// `userDefaultsDisable` branch and writes a literal `false`, which `Name.init`'s
    /// `setInitialShortcutIfNeeded` (guarded on the key being absent) can never re-seed — the
    /// default is gone for good, with nothing in the UI to bring it back.
    enum ClearAction: Equatable {
        case reset
        case clear
    }

    static func clearAction(hasInitial: Bool) -> ClearAction {
        hasInitial ? .reset : .clear
    }
}

/// Chip that records the global "Dictate" shortcut directly from `NSEvent`, styled like GlassKit's
/// other chips (`PopupControl`/`GlassButton`). Replaces the library's capture control, whose capture
/// path lives entirely inside `NSSearchField.becomeFirstResponder()` and is re-armed on every
/// `NSWindow.didBecomeKeyNotification`. `GlassWindow` (`WindowManager.swift`) is a borderless window,
/// reused across opens, with `canBecomeKey`/`canBecomeMain` force-overridden to `true` — it churns
/// through key notifications in a way the library control was never written to tolerate, so
/// the field never keeps first-responder status, its internal event monitor never installs, and every
/// keystroke falls through to AppKit's default unhandled-keyDown beep. A plain local event monitor
/// (ported from mac-utils' `ShortcutRecorder`, proven working inside the same `GlassWindow` pattern)
/// sidesteps first-responder/key-window state entirely.
struct ShortcutRecorder: View {
    let name: KeyboardShortcuts.Name
    /// Rejection/warning text, rendered by the OWNING view (left-aligned under the settings row)
    /// rather than inside this trailing-aligned control chip.
    @Binding var hint: String?
    /// Identity of whichever recorder (in the owning view's group) is currently armed, shared
    /// across sibling `ShortcutRecorder`s so at most one can capture at a time — arming one
    /// disarms any other, instead of stranding it mid-capture.
    @Binding var activeName: KeyboardShortcuts.Name?
    var onShortcutChanged: () -> Void = {}
    @State private var armed = false
    @State private var localMonitor: Any?
    /// Owns the enable/disable half of capture — see `ShortcutCaptureSession`. Built in `onAppear`
    /// because `name` isn't available to a property initializer.
    @State private var capture: ShortcutCaptureSession?
    // `KeyboardShortcuts.getShortcut` isn't `@Observable`/`@AppStorage`-backed, so reading it
    // directly in `body` (e.g. via `displayValue`) never triggers a re-render on change — this
    // mirrors it into view state, updated at every call site that mutates the underlying shortcut.
    @State private var currentShortcut: KeyboardShortcuts.Shortcut?

    private static let functionKeys: Set<NSEvent.SpecialKey> = [
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12,
        .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,
    ]

    var body: some View {
        HStack(spacing: 6) {
            Button {
                armed ? stopRecording() : startRecording()
            } label: {
                Text(armed ? "Press shortcut…" : displayValue)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(armed ? Color.csAccent : Color.csTitle)
                    .lineLimit(1)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 96)
                    .glassHoverHighlight(cornerRadius: 7)
                    .chipBackground(border: armed ? Color.csAccent.opacity(0.55) : Color.csBorder)
            }
            .buttonStyle(.plain)

            if !armed {
                switch ShortcutCaptureSession.clearAction(hasInitial: name.initialShortcut != nil) {
                case .reset:
                    // Always offered, even with nothing set — a cleared default is exactly the
                    // state this button exists to undo.
                    GhostIconButton(systemName: "arrow.counterclockwise", hoverTint: .csAccent) {
                        if name == .dictate, !RecordingShortcuts.canSuspendForCapture {
                            hint = ShortcutCaptureSession.heldDictationHint
                            return
                        }
                        if let initial = name.initialShortcut,
                            let conflict = ShortcutCaptureSession.conflict(initial, for: name)
                        {
                            hint = conflict
                            return
                        }
                        KeyboardShortcuts.reset(name)
                        currentShortcut = KeyboardShortcuts.getShortcut(for: name)
                        hint = nil
                        onShortcutChanged()
                    }
                    .help("Reset to default")
                case .clear:
                    if currentShortcut != nil {
                        GhostIconButton(systemName: "xmark.circle", hoverTint: .csRed) {
                            KeyboardShortcuts.setShortcut(nil, for: name)
                            currentShortcut = nil
                            hint = nil
                            onShortcutChanged()
                        }
                        .help("Clear shortcut")
                    }
                }
            }
        }
        .onAppear {
            if capture == nil { capture = ShortcutCaptureSession(name: name) }
            currentShortcut = KeyboardShortcuts.getShortcut(for: name)
        }
        .onDisappear { stopRecording() }
        .onChange(of: activeName) { _, newValue in
            if armed, newValue != name { stopRecording(yieldActive: false) }
        }
        // Focus loss is the one disarm the local monitor can never deliver: it only sees key
        // events routed to this app.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if armed { stopRecording() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard armed else { return }
            capture?.resignKey(of: note.object as? NSWindow)
            if capture?.isArmed == false { finishDisarm() }
        }
    }

    private var displayValue: String {
        currentShortcut.map(KeyDisplay.label(for:)) ?? "Record Shortcut"
    }

    private func startRecording() {
        let session = capture ?? ShortcutCaptureSession(name: name)
        guard session.arm(in: NSApp.keyWindow) else {
            hint = ShortcutCaptureSession.heldDictationHint
            return
        }
        capture = session
        armed = true
        hint = nil
        activeName = name
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil  // swallow — matches RecorderCocoa's own consume-while-recording behavior
        }
    }

    /// `yieldActive: false` when disarming because a SIBLING recorder just claimed `activeName` —
    /// clearing it here would immediately unclaim what that sibling just set.
    private func stopRecording(yieldActive: Bool = true) {
        capture?.disarm()
        finishDisarm(yieldActive: yieldActive)
    }

    /// The view-state half of disarming — split out so the focus-loss path, which disarms through
    /// the session directly, ends in the same place.
    private func finishDisarm(yieldActive: Bool = true) {
        armed = false
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if yieldActive, activeName == name {
            activeName = nil
        }
    }

    private func handle(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad])

        // Bare Escape (no modifiers) cancels recording, matching the field-editor convention.
        // Any modified Escape combo — e.g. `.cancelDictation`'s own default ⌃⌥⎋ — falls through
        // to normal capture instead, so the recorder can capture its own default back.
        if event.keyCode == kVK_Escape, modifiers.isEmpty {
            stopRecording()
            return
        }

        let isBareFunctionKey = event.specialKey.map(Self.functionKeys.contains) ?? false

        // Shift as the ONLY modifier is a Carbon-level limitation — the hotkey would register but
        // never fire — so it stays rejected. Everything else is allowed, including bare keys:
        // the owner's explicit choice, accepting that a bare key is swallowed system-wide.
        guard modifiers != [.shift] else {
            hint = "Shift alone can't be a modifier — combine it with ⌘⌥⌃ or drop it."
            return
        }
        guard let shortcut = KeyboardShortcuts.Shortcut(event: event) else {
            hint = "That key combination can't be used as a shortcut."
            return
        }
        let isBareOrdinaryKey = modifiers.subtracting([.shift, .function]).isEmpty && !isBareFunctionKey
        if isBareOrdinaryKey, RecordingShortcuts.requiresModifierForOrdinaryKey(name) {
            hint = "Use Control, Option or Command with another key."
            return
        }

        if let conflict = ShortcutCaptureSession.conflict(shortcut, for: name) {
            hint = conflict
            return
        }
        KeyboardShortcuts.setShortcut(shortcut, for: name)
        currentShortcut = shortcut
        stopRecording()
        onShortcutChanged()
        // Post-capture warnings, not rejections: the shortcut IS set. Registration is checked last
        // because it can only be read after `stopRecording()` has re-enabled the name.
        if let conflict = capture?.registrationHint() {
            hint = conflict
        } else if shortcut.isTakenBySystem {
            hint = ShortcutCaptureSession.systemHint
        } else if isBareOrdinaryKey {
            hint =
                "Bare key: \(KeyDisplay.label(for: shortcut)) now triggers this shortcut everywhere and won't type in other apps."
        } else {
            hint = nil
        }
    }
}

/// Friendly names for the non-character keys `KeyboardShortcuts.Shortcut`'s own `description`
/// renders as a glyph or leaves opaque (Page Up/Down, Home/End, F-keys, keypad keys, …). Character
/// keys and arrows already render correctly through the library's own per-keyboard-layout
/// description, so those fall through to it unchanged.
enum KeyDisplay {
    private static let names: [Int: String] = [
        kVK_PageUp: "Page Up",
        kVK_PageDown: "Page Down",
        kVK_Home: "Home",
        kVK_End: "End",
        kVK_Space: "Space",
        kVK_Return: "Return",
        kVK_Tab: "Tab",
        kVK_Escape: "Esc",
        kVK_Delete: "Delete",
        kVK_ForwardDelete: "Forward Delete",
        kVK_Help: "Help",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        kVK_ANSI_Keypad0: "Keypad 0", kVK_ANSI_Keypad1: "Keypad 1", kVK_ANSI_Keypad2: "Keypad 2",
        kVK_ANSI_Keypad3: "Keypad 3", kVK_ANSI_Keypad4: "Keypad 4", kVK_ANSI_Keypad5: "Keypad 5",
        kVK_ANSI_Keypad6: "Keypad 6", kVK_ANSI_Keypad7: "Keypad 7", kVK_ANSI_Keypad8: "Keypad 8",
        kVK_ANSI_Keypad9: "Keypad 9",
        kVK_ANSI_KeypadClear: "Keypad Clear",
        kVK_ANSI_KeypadDivide: "Keypad Divide",
        kVK_ANSI_KeypadMultiply: "Keypad Multiply",
        kVK_ANSI_KeypadMinus: "Keypad Minus",
        kVK_ANSI_KeypadPlus: "Keypad Plus",
        kVK_ANSI_KeypadDecimal: "Keypad Decimal",
        kVK_ANSI_KeypadEquals: "Keypad Equals",
        kVK_ANSI_KeypadEnter: "Enter",
    ]

    /// ⌃⌥⇧⌘ — the order macOS itself uses for modifier glyphs.
    private static func modifierPrefix(_ modifiers: NSEvent.ModifierFlags) -> String {
        var prefix = ""
        if modifiers.contains(.control) { prefix += "⌃" }
        if modifiers.contains(.option) { prefix += "⌥" }
        if modifiers.contains(.shift) { prefix += "⇧" }
        if modifiers.contains(.command) { prefix += "⌘" }
        return prefix
    }

    @MainActor
    static func label(for shortcut: KeyboardShortcuts.Shortcut) -> String {
        guard let name = names[shortcut.carbonKeyCode] else { return "\(shortcut)" }
        return modifierPrefix(shortcut.modifiers) + name
    }
}
