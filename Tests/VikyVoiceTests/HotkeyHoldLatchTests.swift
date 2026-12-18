import Foundation
import KeyboardShortcuts
import Testing

@testable import VikyVoice

/// A held dictate key keeps repeating key-downs until its key-up. When the take stops on its own at
/// the length limit while the key is still down, recording is over, so a repeat must not read as a
/// fresh press — it would start a new take, and the eventual key-up would stop that one.
@MainActor
struct HotkeyHoldLatchTests {
    private final class Probe {
        var recording = false
        var starts = 0
        var stops = 0
        var take: UUID?
    }

    private func controller(_ probe: Probe, mode: HotkeyMode = .hold) -> HotkeyController {
        HotkeyController(
            modeProvider: { mode }, isRecording: { probe.recording },
            onStart: {
                probe.starts += 1
                probe.recording = true
                probe.take = UUID()
                return probe.take
            },
            onStop: {
                probe.stops += 1
                probe.recording = false
            },
            onReleaseHold: {
                guard $0 == probe.take else { return }
                probe.stops += 1
                probe.recording = false
            },
            onToggleListening: {}, onCancel: {}, onTogglePause: {}, onOpenMainWindow: {},
            registersShortcuts: false)
    }

    @Test("a repeat after an auto-stop starts nothing, and the hold's key-up stops once")
    func repeatAfterAutoStopStartsNothing() {
        let probe = Probe()
        let hotkey = controller(probe)

        hotkey.handleKeyDown()
        hotkey.handleKeyDown()
        probe.recording = false  // the take reached its limit and freed capture
        hotkey.handleKeyDown()
        hotkey.handleKeyUp()

        #expect(probe.starts == 1)
        #expect(probe.stops == 1)
    }

    @Test("the next press after the key-up starts a new take")
    func keyUpReleasesTheLatch() {
        let probe = Probe()
        let hotkey = controller(probe)

        hotkey.handleKeyDown()
        hotkey.handleKeyUp()
        hotkey.handleKeyDown()

        #expect(probe.starts == 2)
    }

    @Test("a hold that starts over a widget recording does not own it on release")
    func widgetRecordingSurvivesUnrelatedHold() {
        let probe = Probe()
        probe.recording = true
        let hotkey = controller(probe)
        hotkey.handleKeyDown()
        hotkey.handleKeyUp()
        #expect(probe.starts == 0)
        #expect(probe.stops == 0)
        #expect(probe.recording)
    }

    @Test("a key still down after a widget stop cannot stop a later take")
    func widgetRestartBeforeRelease() {
        let probe = Probe()
        let hotkey = controller(probe)
        hotkey.handleKeyDown()
        probe.recording = false
        hotkey.handleKeyDown()
        #expect(probe.starts == 1)
        probe.recording = true
        probe.take = UUID()
        hotkey.handleKeyUp()
        #expect(probe.stops == 0)
        #expect(probe.recording)
    }

    @Test("arming a different shortcut waits for the hold release")
    func shortcutRecorderKeepsHeldDictationReleaseAvailable() {
        let probe = Probe()
        let hotkey = controller(probe)
        var suspensions = 0
        let recorder = ShortcutCaptureSession(
            name: .startMeeting, suspend: { _ in suspensions += 1 }, resume: { _ in },
            isRegistered: { _ in true }, canSuspend: { !hotkey.isHoldingDictationKey })

        hotkey.handleKeyDown()
        #expect(!recorder.arm())
        #expect(!recorder.isArmed)
        #expect(suspensions == 0)
        #expect(probe.recording)

        hotkey.handleKeyUp()
        #expect(probe.stops == 1)
        #expect(!probe.recording)
        #expect(recorder.arm())
        #expect(recorder.isArmed)
        #expect(suspensions == 1)
    }

    @Test("the menu fallback releases the same take when the matching raw key-up is missed")
    func physicalReleaseDuringMenuFinishesTheHeldTake() {
        let probe = Probe()
        let hotkey = controller(probe)
        let key = UInt16(KeyboardShortcuts.Key.space.rawValue)
        hotkey.handleKeyDown(keyCode: key)

        hotkey.reconcileHoldRelease { $0 == key }
        #expect(probe.recording)
        #expect(probe.stops == 0)

        hotkey.reconcileHoldRelease { _ in false }
        hotkey.handleKeyUp()
        #expect(!probe.recording)
        #expect(probe.stops == 1)

        hotkey.handleKeyDown(keyCode: key)
        #expect(probe.starts == 2)
    }
}
