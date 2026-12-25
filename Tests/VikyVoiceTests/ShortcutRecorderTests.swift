import AppKit
import KeyboardShortcuts
import Testing

@testable import VikyVoice

@Suite("Shortcut capture session")
@MainActor
struct ShortcutRecorderTests {
    /// Records what the session did to the global hotkey, standing in for `KeyboardShortcuts`'
    /// Carbon registration (which needs a live handler and a real event tap).
    private final class HotkeyProbe {
        var suspends = 0
        var resumes = 0
        var registered = true
    }

    private func makeSession(
        name: KeyboardShortcuts.Name = .togglePause, probe: HotkeyProbe
    ) -> ShortcutCaptureSession {
        ShortcutCaptureSession(
            name: name,
            suspend: { _ in probe.suspends += 1 },
            resume: { _ in probe.resumes += 1 },
            isRegistered: { _ in probe.registered })
    }

    @Test("a name with a default offers Reset; one without offers Clear")
    func clearActionFollowsTheDefault() {
        #expect(
            ShortcutCaptureSession.clearAction(hasInitial: KeyboardShortcuts.Name.dictate.initialShortcut != nil)
                == .reset)
        #expect(
            ShortcutCaptureSession.clearAction(
                hasInitial: KeyboardShortcuts.Name.cancelDictation.initialShortcut != nil) == .reset)
        #expect(
            ShortcutCaptureSession.clearAction(hasInitial: KeyboardShortcuts.Name.togglePause.initialShortcut != nil)
                == .clear)
        #expect(
            ShortcutCaptureSession.clearAction(hasInitial: KeyboardShortcuts.Name.openMainWindow.initialShortcut != nil)
                == .clear)
        #expect(KeyboardShortcuts.Name.toggleRecordingPause.initialShortcut == nil)
        #expect(KeyboardShortcuts.Name.stopRecording.initialShortcut == nil)
    }

    @Test("the same shortcut cannot both pause a take and discard it by pausing Viky")
    func conflictingPauseActions() {
        let chord = KeyboardShortcuts.Shortcut(.space, modifiers: [.control, .option])
        let assigned: @MainActor (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = {
            $0 == .togglePause ? chord : nil
        }
        #expect(ShortcutCaptureSession.conflict(chord, for: .toggleRecordingPause, assigned: assigned) != nil)
        #expect(ShortcutCaptureSession.conflict(chord, for: .stopRecording, assigned: assigned) != nil)
        #expect(ShortcutCaptureSession.conflict(chord, for: .togglePause, assigned: assigned) == nil)
    }

    @Test("arming suspends the global hotkey exactly once")
    func armSuspendsOnce() {
        let probe = HotkeyProbe()
        let session = makeSession(probe: probe)

        session.arm()
        session.arm()

        #expect(session.isArmed)
        #expect(probe.suspends == 1)
        #expect(probe.resumes == 0)
    }

    /// The regression: ⌘Tab away mid-capture used to leave the name disabled for the rest of the
    /// session, because only a button press or a captured key ever re-enabled it.
    @Test("losing app focus while armed puts the global hotkey back")
    func resignActiveRestoresTheHotkey() {
        let probe = HotkeyProbe()
        let session = makeSession(probe: probe)

        session.arm()
        session.resignActive()

        #expect(session.isArmed == false)
        #expect(probe.resumes == 1)
    }

    @Test("a disarm with nothing armed doesn't re-enable anything")
    func idleDisarmIsANoOp() {
        let probe = HotkeyProbe()
        let session = makeSession(probe: probe)

        session.resignActive()
        session.disarm()

        #expect(probe.resumes == 0)
    }

    @Test("only the window the capture was armed in cancels it")
    func resignKeyIsScopedToTheArmedWindow() {
        let probe = HotkeyProbe()
        let session = makeSession(probe: probe)
        let armedWindow = NSWindow()
        let otherWindow = NSWindow()

        session.arm(in: armedWindow)
        session.resignKey(of: otherWindow)
        #expect(session.isArmed)
        #expect(probe.resumes == 0)

        session.resignKey(of: armedWindow)
        #expect(session.isArmed == false)
        #expect(probe.resumes == 1)
    }

    @Test("a capture armed without a window disarms on any resign-key")
    func windowlessCaptureFailsSafe() {
        let probe = HotkeyProbe()
        let session = makeSession(probe: probe)

        session.arm(in: nil)
        session.resignKey(of: NSWindow())

        #expect(session.isArmed == false)
        #expect(probe.resumes == 1)
    }

    @Test("a shortcut that stored but never registered reports the conflict hint")
    func unregisteredShortcutHintsAConflict() {
        let probe = HotkeyProbe()
        let session = makeSession(probe: probe)

        probe.registered = true
        #expect(session.registrationHint() == nil)

        probe.registered = false
        #expect(session.registrationHint() == ShortcutCaptureSession.conflictHint)
    }
}
