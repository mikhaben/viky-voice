import KeyboardShortcuts
import Testing

@testable import VikyVoice

@MainActor
struct RecordingShortcutTests {
    @Test(
        "new recording bindings participate in the existing collision check",
        arguments: [
            "startMeeting", "toggleMeetingPause", "muteMeeting", "stopMeeting", "cancelMeeting", "muteRecording",
        ])
    func newBindingCannotDuplicateDictationKey(rawName: String) {
        let binding = KeyboardShortcuts.Name(rawName)
        let chord = KeyboardShortcuts.Shortcut(.m, modifiers: [.control, .option])
        let assigned: @MainActor (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = {
            $0 == binding ? chord : nil
        }

        #expect(ShortcutCaptureSession.conflict(chord, for: .dictate, assigned: assigned) != nil)
    }

    @Test("meeting inherits pause, Stop and Cancel on the dictation binding only")
    func sharedMeetingCommands() {
        #expect(meetingAction(.toggleRecordingPause, inherits: true) == .pauseMeeting)
        #expect(meetingAction(.stopRecording, inherits: true) == .stopMeeting)
        #expect(meetingAction(.cancelDictation, inherits: true) == .cancelMeeting)
        #expect(meetingAction(.toggleMeetingPause, inherits: true) == nil)
        #expect(meetingAction(.stopMeeting, inherits: true) == nil)
        #expect(meetingAction(.cancelMeeting, inherits: true) == nil)

        #expect(meetingAction(.toggleMeetingPause, inherits: false) == .pauseMeeting)
        #expect(meetingAction(.stopMeeting, inherits: false) == .stopMeeting)
        #expect(meetingAction(.cancelMeeting, inherits: false) == .cancelMeeting)
        #expect(meetingAction(.toggleRecordingPause, inherits: false) == nil)
        #expect(meetingAction(.stopRecording, inherits: false) == nil)
        #expect(meetingAction(.cancelDictation, inherits: false) == nil)
        #expect(meetingAction(.dictate, inherits: true) == nil)
        #expect(meetingAction(.togglePause, inherits: true) == nil)
    }

    @Test("mic mute and Start retain separate meeting bindings in either mode", arguments: [false, true])
    func independentMeetingBindings(inherits: Bool) {
        #expect(RecordingShortcuts.Action.startMeeting.binding(usesDictationKeys: inherits) == .startMeeting)
        #expect(meetingAction(.muteMeeting, inherits: inherits) == .muteMeeting)
        #expect(meetingAction(.muteRecording, inherits: inherits) == nil)
    }

    @Test("starting allows Stop or Cancel before mic mute and pause are available")
    func controlAvailability() {
        #expect(meetingAction(.stopRecording, inherits: true, canControl: false) == .stopMeeting)
        #expect(meetingAction(.cancelDictation, inherits: true, canControl: false) == .cancelMeeting)
        #expect(meetingAction(.toggleRecordingPause, inherits: true, canControl: false) == nil)
        #expect(meetingAction(.muteMeeting, inherits: true, canControl: false) == nil)
        #expect(meetingAction(.cancelMeeting, inherits: false, canControl: false, canStop: false) == nil)
    }

    private func meetingAction(
        _ name: KeyboardShortcuts.Name, inherits: Bool, canControl: Bool = true, canStop: Bool = true
    ) -> RecordingShortcuts.Action? {
        RecordingShortcuts.meetingAction(
            for: name, usesDictationKeys: inherits, canControl: canControl, canStop: canStop)
    }
}
