# Dictation and widget

Turn speech into text at the cursor or wherever the user chooses to send it.

## Sub-features

- `record` uses hold, toggle or voice activation. `widget` distinguishes arming, recording and work after Stop.
- `delivery` chooses between paste, clipboard and an active MCP route.

## How a user gets there

Click the idle widget to record, or use the default ⌃⌥Space shortcut. Click the animation to
pause or resume the current take. Right-click and choose **Stop recording** to transcribe
what you kept or **Cancel recording** to discard it. Enable **Detailed View** in the widget
menu for an elapsed clock and dedicated mic mute and pause buttons during a take.
⌃⌥Esc cancels dictation. Dragging the widget moves it without changing the recording.
For [meetings](meetings.md), right-click the idle widget and choose **Start meeting recording**.

The microphone stays open during pause or mute, so macOS can keep showing the microphone
indicator. The capture gate excludes paused and muted samples before they enter transcription
or the saved audio. Muting keeps the take clock running. Pausing freezes it, and resuming
keeps your mic mute choice. Stop while paused to finish the audio you kept.

Settings → Recording → **Keep Bluetooth mic warm** can speed up repeat manual dictation.
It is off by default. After Stop, the Bluetooth mic can stay active for up to 20 seconds.
Only the system default or the exact selected mic can stay warm. When the saved mic is missing,
Viky can still record with a replacement and releases it after the take.
Playback quality may drop during that time. Viky discards idle audio without saving or sending it.
The menu bar and widget menus show when the mic stays active and offer **Stop keeping mic warm**.
Playing a recording or a spoken reply in Viky releases the hold. Viky also releases it when
another app starts an output stream. Audio on a stream that was already open, including a
paused browser player, can stay in call quality until the hold ends. Changing the input, cancelling,
muting, pausing, starting a meeting or putting the Mac to sleep also releases it. The next
dictation opens its own recording stream. A held headset uses direct capture and excludes
samples from before the recording request. Warming the headset does not add pre-press audio.

For manual dictation the start sound waits for a verified input and a usable signal.
Bluetooth audio below −70 dBFS keeps the widget in its starting state. This check affects
feedback only. Quiet opening samples still reach the recording and recognizer. Viky skips a
late cue after 2.5 seconds and uses visual feedback alone when it cannot verify a Bluetooth
headphone output for the headset mic.

Settings → Shortcuts has separate optional bindings for **Pause / resume dictation**, **Mute /
unmute mic** and **Stop dictation**. **Pause / resume Viky** controls the whole app. Pausing Viky
discards a live take and suppresses delivery of pending results while paused.

During recording, Voice Wave's fine threads drift through a soft haze in quiet passages. Speech
widens the swing. After Stop, the recording color fades to green while Viky processes the take.
Fluid expands with speech and eases into a louder voice even after a delayed frame.

The widget shows up to four lines of live text. In Ember's compact transcript, one line follows
the latest words until recording controls or feedback appear. Scroll back to read earlier text,
then return to the newest words to resume following. The length warning counts down when the
take is near its limit.

The top-right count is green while earlier work is pending and red on failure. Click a compact
error to expand it. Copy error copies a diagnostic. When Viky can identify the setting, Fix in
Settings opens the relevant pane. A failed microphone binding opens Recording settings, and permission
failures open the Mac's microphone permissions. Dismiss closes the take's error without repeating
it as an idle microphone notice.

Settings → **Appearance** switches between **Folio** (matte paper, default) and **Prism**
(frosted glass), selects **Mode** (**Dark**, **Light**, or **Auto**, which follows macOS), picks one
of four **Colors** per theme (Lilac, Herbarium, Carbon or Quince for Folio; Dusk, Lagoon, Flare or
Laser for Prism; each theme remembers its own) and chooses **Widget style**. Changing any of them, or
the macOS appearance, repaints open windows, sheets, menus, the live widget and its cards in place
without rebuilding the widget window, restarting an animation or dropping an active take. The widget
style picker and the welcome tour preview the active color set and mode. Inline control feedback
uses `InlineStatus` (working, progress, info, success, warning, error), while `ToastCenter` shows
auto-dismissing confirmations and persistent error toasts that stay visible until dismissed and are
never displaced by confirmations.

## Viky Widget Studio

Run `make studio` to try the widget independently of your recordings. Choose a style with
1–5, press C to compare, and use the arrow keys to step through states. Actual size leaves
comparison and shows the selected style at desktop size. Float on desktop opens a movable preview.

The demo starts with a sample voice. Microphone uses live levels for motion and discards the
audio. Stop microphone or close Studio to release the input. Switch between Folio and Prism, their
color sets, and light or dark mode from the toolbar to inspect all sixteen looks. Transcripts,
meetings, approvals and errors are simulated. The [studio runner](../../Tools/WidgetStudio/run.sh)
compiles the same renderers and card views as Viky Voice and checks them with synthetic input.

## Where it lives

[HotkeyController](../../Sources/VikyVoice/Support/HotkeyController.swift),
[RecordingShortcuts](../../Sources/VikyVoice/Support/RecordingShortcuts.swift),
[AppState](../../Sources/VikyVoice/AppState.swift),
[DictationSessionFactory](../../Sources/VikyVoice/Engine/DictationSessionFactory.swift),
[StatusWidgetController](../../Sources/VikyVoice/Support/StatusWidgetController.swift) and
[Paster](../../Sources/VikyVoice/Output/Paster.swift).

[WidgetMotionView](../../Sources/VikyVoice/Support/WidgetMotionView.swift) owns the clock and presentation,
handing steady 12 fps idle motion to Core Animation via rolling stretches in
[WidgetIdlePlayback](../../Sources/VikyVoice/Support/WidgetIdlePlayback.swift).
[WidgetMotionPace](../../Sources/VikyVoice/Support/WidgetMotionPace.swift) blends motion and color
from the current frame for all five styles. Each style is a `WidgetMotion` with glow shaders in
[WidgetShaders](../../Sources/VikyVoice/Support/WidgetShaders.swift), ink shaders in
[WidgetInkShaders](../../Sources/VikyVoice/Support/WidgetInkShaders.swift), and per-set/mode theme
tokens in [WidgetTheme](../../Sources/VikyVoice/Support/WidgetTheme.swift),
[WidgetThemeFolioTables](../../Sources/VikyVoice/Support/WidgetThemeFolioTables.swift) and
[WidgetThemePrismTables](../../Sources/VikyVoice/Support/WidgetThemePrismTables.swift).
App chrome and controls live in [UI/Theme](../../Sources/VikyVoice/UI/Theme/Theme.swift),
[ThemeAppearance](../../Sources/VikyVoice/UI/Theme/ThemeAppearance.swift),
[AppearanceSettingsView](../../Sources/VikyVoice/UI/Settings/AppearanceSettingsView.swift),
[InlineStatus](../../Sources/VikyVoice/UI/Kit/InlineStatus.swift),
[ToastCenter](../../Sources/VikyVoice/UI/Kit/ToastCenter.swift) and
[WidgetStylePreview](../../Sources/VikyVoice/UI/Kit/WidgetStylePreview.swift).
[WidgetCardResolver](../../Sources/VikyVoice/Support/WidgetCardResolver.swift) chooses one card.
[WidgetCommand](../../Sources/VikyVoice/Support/WidgetCommand.swift) identifies actions by take.
[WidgetPanelPlacement](../../Sources/VikyVoice/Support/WidgetPanelPlacement.swift) keeps the drop
position separate from the current size of an expanding card.
[CapturePauseGate](../../Sources/VikyVoice/Engine/CapturePauseGate.swift) trims microphone buffers
at pause and resume boundaries using their capture timestamps.
[BluetoothMicReuse](../../Sources/VikyVoice/Audio/BluetoothMicReuse.swift) only arms reuse for a live
manual take after usable audio and a confirmed input UID. The hold has no connection to dictation samples.
`DictationAssembly` chooses the session, microphone claim and recognizer for a take.
The Swift test reference uses [VoiceActivityMonitor](../../Sources/VikyVoice/Audio/VoiceActivityMonitor.swift),
which opens its own capture session beside the take's. At launch,
[VoiceAssembly.rustForLaunch()](../../Sources/VikyVoice/Engine/VoiceAssembly.swift) selects
[RustDictationSession](../../Sources/VikyVoice/Engine/RustDictationSession.swift) and sets the microphone queue size
and shared audio budgets.
[RustVoiceActivityMonitor](../../Sources/VikyVoice/Audio/RustVoiceActivityMonitor.swift) listens and records on one
microphone graph, with the same threshold and timings and no pre-roll. The takes and this monitor share
one `RustDictationRuntime`. Onset, false triggers and device behavior still need qualification.
`AppState.hotkeyModeDidChange` stops listening when onboarding, the menu or Settings leaves Voice Activated.
[TranscriptScroller](../../Sources/VikyVoice/Support/TranscriptScroller.swift) handles both directions.

## How to prove it

Use synthetic audio with [RecordingResponsivenessTests](../../Tests/VikyVoiceTests/RecordingResponsivenessTests.swift).
Assert that the widget stays neutral while arming, starts easing toward violet (red in Ember) at the first usable audio level,
shows amber only when a start outlasts [SlowStartTimer](../../Sources/VikyVoice/Support/SlowStartTimer.swift),
and repeats on the next take. Push consecutive tap-sized buffers and assert that the meter follows each one.
[WidgetInteractionTests](../../Tests/VikyVoiceTests/WidgetInteractionTests.swift) injects a failed microphone
binding on consecutive takes and clicks Dismiss in the mounted widget.
[TakeSessionInjectionTests](../../Tests/VikyVoiceTests/TakeDisposalTests.swift) checks that a successful
delivery leaves a newer take's microphone error and its Settings action on screen.
[WidgetMotionTests](../../Tests/VikyVoiceTests/WidgetMotionTests.swift) reads the painted pixels of every
style for color, loudness, capsule edges, idle movement, hiding, reduced motion and the fallback without a GPU.
Its Fluid onset check measures the outline during microphone and playback onset, including a missed frame.
[WaveEmberTests](../../Tests/VikyVoiceTests/WaveEmberTests.swift) checks for motion in silence and
limits the extra height and highlights during loud speech.
[WidgetTintTests](../../Tests/VikyVoiceTests/WidgetTintTests.swift) checks the original Swift tint curve
at 30 and 60 Hz for recording, processing and playback, plus cancellation across a missed display frame
and the handoff from Ember's inline transcript to its ring.
[WidgetFirstPictureTests](../../Tests/VikyVoiceTests/WidgetFirstPictureTests.swift) checks that the
first frame paints the original recording tint from idle and during an interrupted fade. It also checks
that an unfinished frame from the previous state never appears over a new take.
Check that cancellation shudders in red for 0.7 seconds, keeps the label up for 1.25 seconds
in total and yields immediately to a new take.
[WidgetInteractionTests](../../Tests/VikyVoiceTests/WidgetInteractionTests.swift) checks the
mounted Detailed View controls and menu, cancellation feedback and resuming the same take.
[DictationPauseTests](../../Tests/VikyVoiceTests/DictationPauseTests.swift) checks delayed buffers,
streaming delivery and saved audio across pause and mute transitions.
The pause, silence, key-read, voice sample and overlapping-take tests run against both assemblies through
[ScriptedMicrophone](../../Tests/VikyVoiceTests/ScriptedMicrophone.swift).
[BluetoothMicReuseTests](../../Tests/VikyVoiceTests/BluetoothMicReuseTests.swift) use a fake hold and
scripted Rust capture to check opt-in, stale events, microphone release and which samples reach
recognition and recording history.
[MicrophoneOwnershipTests](../../Tests/VikyVoiceTests/MicrophoneOwnershipTests.swift) checks late finishes, a busy
microphone, shared audio budgets and a new take pressed while a cancelled one is still opening.
It also checks which disconnects stop a take when a saved microphone is missing at startup.
[VoiceActivationTests](../../Tests/VikyVoiceTests/VoiceActivationTests.swift) runs `AppState` on the Rust monitor.
It checks the samples each utterance keeps, pausing, mode changes, the handoff to a meeting or voice sample, and a
lost microphone. It switches recognizers during settings load and checks where buffered speech goes.
[BlankRecoveryTests](../../Tests/VikyVoiceTests/BlankRecoveryTests.swift) checks which blank results keep a recording.
[WidgetDragTests](../../Tests/VikyVoiceTests/WidgetDragTests.swift) exercises interrupted motion,
display boundaries, and a live transcript growing during a drag.
[CaptureSilenceTests](../../Tests/VikyVoiceTests/CaptureSilenceTests.swift) checks an input that opens with exact zeros.
[LiveTakeTests](../../Tests/VikyVoiceTests/LiveTakeTests.swift) exercises cue timing and ownership.
[BluetoothMicHoldTests](../../Tests/VikyVoiceTests/BluetoothMicHoldTests.swift) and
[BluetoothMicReuseTests](../../Tests/VikyVoiceTests/BluetoothMicReuseTests.swift) check the idle
deadline, release conditions and separation of consecutive takes with synthetic inputs.
Pause remains available after the first buffer. Stop and Cancel also work while the input opens.
The recorder log reports elapsed time from the recording request to microphone setup, the first
buffer and the first signal.
[WidgetStreamTests](../../Tests/VikyVoiceTests/WidgetStreamTests.swift) checks corrections
and scroll position. [WidgetErrorTests](../../Tests/VikyVoiceTests/WidgetErrorTests.swift) checks
what can reach the card, clipboard and failure notifications. Notifications use the same
provider summaries as the card, including when a preview fails after playback begins.
[DictationRouteDeliveryTests](../../Tests/VikyVoiceTests/DictationRouteDeliveryTests.swift)
and [DeliveryOriginCaptureTests](../../Tests/VikyVoiceTests/DeliveryOriginCaptureTests.swift) check
the handoff without pasting into another app.
[ThemeP1Tests](../../Tests/VikyVoiceTests/ThemeP1Tests.swift),
[ThemeP2aTests](../../Tests/VikyVoiceTests/ThemeP2aTests.swift),
[WidgetThemePlumbingTests](../../Tests/VikyVoiceTests/WidgetThemePlumbingTests.swift) and
[WidgetStateGapTests](../../Tests/VikyVoiceTests/WidgetStateGapTests.swift) cover theme defaults,
contrast, live switching, toast priority, cached widget previews and widget state surfaces.

## Gotchas

- Voice Activated can buffer speech while settings load. Keep the provider, endpoint, model and
  key chosen at the speech edge through any wait for a previous take. Add snippet triggers once
  they load. Manual recording can use a provider selected during startup before the mic opens.
  Cancel during STT retains captured audio.
- While a take opens, `liveTake` can still hold the previous dictation or voice sample. Use `capturingTake` to act
  on the take that owns the microphone, and `voiceSampleOwnsCapture` to tell a sample from a dictation. Both
  compare against `liveTrace`, the current claim.
- One unplug reaches the app twice, from the Engine and from AVFoundation. The first hands the take off, so the
  second does nothing. Either can arrive after the next take has claimed the same microphone.
  [CaptureDeviceObserver](../../Sources/VikyVoice/Audio/CaptureDeviceObserver.swift) reads the owning take on the
  thread that posts the notification, before it looks up the device, because the next take can claim the microphone
  during that lookup. `handleDeviceLoss` ignores a loss that names another take. A take holds
  startup losses until it knows the opened device. A missing pin must not stop a working
  fallback. A device reconnect re-arms interrupted Voice Activated listening and resolves the input
  again. Keep the pin so it can rebind by model. The disconnect notice takes the place of the take's
  no-speech notice, and capture teardown does not wait for notification permission.
- With the MacBook's lid closed its own microphone is off in hardware, yet macOS keeps listing it and sends no
  connect or disconnect. The Engine treats it as unplugged: a take that would use it records from another wired
  microphone, or fails with `input-lid-closed` when there is none, and closing the lid mid-take arrives as a device
  loss. While another microphone works, the Engine moves the take and Voice Activated listening to it, also when the
  MacBook's microphone was chosen by hand, and `LiveTake.continueOnReplacement` follows that microphone so losing it
  too still ends the take. With no other microphone the take ends and is delivered. `CaptureDeviceObserver` follows
  the lid through the Engine, posts `macLidMoved` for Voice Activated listening and the Recording settings list, and
  re-arms listening when the lid opens, including listening that could not start because the lid was closed.
- The Rust monitor owns the microphone while it listens. Another capture must wait for it to close, which happens
  after `stop()` returns. Stopping a take mid-sentence ignores the rest of that sentence until 1.5 s of silence.
- Rust recognition reports a blank as a failure only when a qualified speech detector heard speech. No
  detector is qualified, so a blank result is discarded like silence.
- macOS delivers 100 ms tap buffers from a 48 kHz input even when the Engine asks for a smaller size.
  The Engine limits level events to one per 0.2 s of audio by default, which skips at least every other
  buffer. Dictation sets `levelEventInterval` to 0 so the meter follows every buffer.
- `WidgetVoiceSignal` derives 16 bands from loudness and onsets. The meter supplies one value per update.
- A visible idle widget moves slowly at 12 fps. Local model warm-up shows a “Warming up” label
  on the resting capsule; the animation carries state color, and the rim changes only for armed listening
  and error or cancelled states.
  Paused, covered and unmounted widgets stop drawing after settling. Steady idle plays rolling 12 fps
  stretches on the render server while releasing live IOSurface buffers. Work and a steady voice draw at 30 fps, and
  a rising voice or a state change at 60 fps. Metal compiles off the main thread at launch, and a flat
  shape stands in until it is ready.
- Read current paste permission via Accessibility. CG event preflight can remain stale after a grant.
  Secure Input governs reading other processes' keystrokes, so gating synthetic paste on it blocks
  valid destinations. The clipboard restore task only restores while its marker still owns the item.
- The borderless picker needs the local event-monitor shortcut recorder. A global function key can
  be a media event depending on system settings.
- Full-screen Spaces and borderless screen-covering windows need separate signals.
  [FullScreenSpacesTests](../../Tests/VikyVoiceTests/FullScreenSpacesTests.swift) covers both.
- Vocabulary terms and freeform prompts are different provider boundaries. Mistral uses repeated
  spelling-bias terms. App language hint behavior follows the Engine's support table.
