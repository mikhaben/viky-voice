import AppKit
import Carbon.HIToolbox
import Combine
import KeyboardShortcuts
import SwiftUI

@MainActor
final class ShortcutCaptureSession {
    static let conflictHint = "That combination is already taken by another app — pick a different one."
    static let systemHint = "macOS already uses that combination — it may never reach Viky Voice."
    static let heldDictationHint = "Release the dictation shortcut before changing shortcuts."

    static func conflict(
        _ shortcut: KeyboardShortcuts.Shortcut,
        for name: KeyboardShortcuts.Name,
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
    private let isConfigured: @MainActor () -> Bool
    private weak var armedWindow: NSWindow?

    private(set) var isArmed = false

    init(
        name: KeyboardShortcuts.Name,
        suspend: @escaping @MainActor (KeyboardShortcuts.Name) -> Void = RecordingShortcuts.suspendForCapture,
        resume: @escaping @MainActor (KeyboardShortcuts.Name) -> Void = RecordingShortcuts.resumeAfterCapture,
        isRegistered: @escaping @MainActor (KeyboardShortcuts.Name) -> Bool = RecordingShortcuts
            .isRegisteredAfterCapture,
        canSuspend: @escaping @MainActor () -> Bool = { RecordingShortcuts.canSuspendForCapture },
        isConfigured: @escaping @MainActor () -> Bool = { RecordingShortcuts.hasConfiguredShortcuts }
    ) {
        self.name = name
        self.suspend = suspend
        self.resume = resume
        self.isRegistered = isRegistered
        self.canSuspend = canSuspend
        self.isConfigured = isConfigured
    }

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

    func resignActive() {
        disarm()
    }

    func resignKey(of window: NSWindow?) {
        guard isArmed, armedWindow == nil || window === armedWindow else { return }
        disarm()
    }

    func registrationHint() -> String? {
        isRegistered(name) ? nil : Self.conflictHint
    }

    func restConflictHint(for shortcut: KeyboardShortcuts.Shortcut?) -> String? {
        guard shortcut != nil, isConfigured() else { return nil }
        return registrationHint()
    }

    enum ClearAction: Equatable {
        case reset
        case clear
    }

    static func clearAction(hasInitial: Bool) -> ClearAction {
        hasInitial ? .reset : .clear
    }
}

struct ShortcutRecorder: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let name: KeyboardShortcuts.Name
    @Binding var hint: String?
    @Binding var activeName: KeyboardShortcuts.Name?
    var onShortcutChanged: () -> Void = {}

    @State private var armed = false
    @State private var hovering = false
    @State private var localMonitor: Any?
    @State private var capture: ShortcutCaptureSession
    @State private var currentShortcut: KeyboardShortcuts.Shortcut?

    init(
        name: KeyboardShortcuts.Name,
        hint: Binding<String?>,
        activeName: Binding<KeyboardShortcuts.Name?>,
        onShortcutChanged: @escaping () -> Void = {}
    ) {
        self.name = name
        self._hint = hint
        self._activeName = activeName
        self.onShortcutChanged = onShortcutChanged
        self._capture = State(initialValue: ShortcutCaptureSession(name: name))
        self._currentShortcut = State(initialValue: KeyboardShortcuts.getShortcut(for: name))
    }

    private static let functionKeys: Set<NSEvent.SpecialKey> = [
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12,
        .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,
    ]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.controlRadius, style: .continuous)
        HStack(spacing: 6) {
            Button {
                armed ? stopRecording() : startRecording()
            } label: {
                Text(armed ? "Press shortcut…" : displayValue)
                    .textRole(currentShortcut == nil || armed ? .control : .mono)
                    .foregroundStyle(chipForeground)
                    .lineLimit(1)
                    .padding(.horizontal, theme.id == .folio ? 16 : 13)
                    .frame(minWidth: 112, minHeight: theme.metrics.controlHeight)
                    .fixedSize(horizontal: true, vertical: false)
                    .background { chipBackground(shape: shape) }
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .pointerOnHover { hovering = $0 }
            .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
            .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: armed)

            if !armed {
                switch ShortcutCaptureSession.clearAction(hasInitial: name.initialShortcut != nil) {
                case .reset:
                    IconButton(
                        systemName: "arrow.counterclockwise",
                        accessibilityLabel: "Reset shortcut",
                        hoverTint: .accent
                    ) {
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
                        hint = capture.restConflictHint(for: currentShortcut)
                        onShortcutChanged()
                    }
                    .help("Reset to default")
                case .clear:
                    if currentShortcut != nil {
                        IconButton(
                            systemName: "xmark.circle",
                            accessibilityLabel: "Clear shortcut",
                            hoverTint: .danger
                        ) {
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
        .onPageAppear {
            let shortcut = KeyboardShortcuts.getShortcut(for: name)
            if currentShortcut != shortcut { currentShortcut = shortcut }
            if hint == nil, let conflict = capture.restConflictHint(for: shortcut) {
                hint = conflict
            }
        }
        .onPageHidden {
            if armed || capture.isArmed { stopRecording() }
        }
        .onDisappear { stopRecording() }
        .onChange(of: activeName) { _, newValue in
            if armed, newValue != name { stopRecording(yieldActive: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if armed { stopRecording() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard armed else { return }
            capture.resignKey(of: note.object as? NSWindow)
            if !capture.isArmed { finishDisarm() }
        }
    }

    private var chipForeground: Color {
        if armed {
            return theme.color(.accent, for: colorScheme)
        }
        switch theme.id {
        case .folio:
            return theme.color(.accent, for: colorScheme)
        case .prism:
            return theme.color(.title, for: colorScheme)
        }
    }

    @ViewBuilder
    private func chipBackground(shape: RoundedRectangle) -> some View {
        switch theme.id {
        case .folio:
            let fillRole: FillRole = armed ? .controlHover : (hovering ? .controlHover : .control)
            shape
                .fill(.fill(fillRole))
                .shadow(
                    color: armed ? .clear : theme.color(.shadow, for: colorScheme).opacity(0.85),
                    radius: armed ? 0 : 4.5,
                    x: 0,
                    y: armed ? 0 : 2.5
                )
                .overlay {
                    if armed {
                        shape.strokeBorder(.fill(.focusRing), lineWidth: 2)
                    } else {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    theme.color(.topHighlight, for: colorScheme),
                                    theme.color(.bottomEdge, for: colorScheme),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    }
                }
        case .prism:
            let fillRole: FillRole = armed ? .selected : (hovering ? .controlHover : .control)
            shape
                .fill(.fill(fillRole))
                .overlay {
                    if armed {
                        shape.strokeBorder(.fill(.focusRing), lineWidth: 2)
                    } else {
                        shape.strokeBorder(.fill(.divider), lineWidth: 1)
                    }
                }
        }
    }

    private var displayValue: String {
        currentShortcut.map(KeyDisplay.label(for:)) ?? "Record Shortcut"
    }

    private func startRecording() {
        guard capture.arm(in: NSApp.keyWindow) else {
            hint = ShortcutCaptureSession.heldDictationHint
            return
        }
        armed = true
        hint = nil
        activeName = name
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    private func stopRecording(yieldActive: Bool = true) {
        capture.disarm()
        finishDisarm(yieldActive: yieldActive)
    }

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

        if event.keyCode == kVK_Escape, modifiers.isEmpty {
            stopRecording()
            return
        }

        let isBareFunctionKey = event.specialKey.map(Self.functionKeys.contains) ?? false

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
        if let conflict = capture.registrationHint() {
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
