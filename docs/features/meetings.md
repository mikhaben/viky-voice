# Meetings

Capture a meeting with explicit consent and retain a transcript, playable audio and optional notes.

## Sub-features

- `capture` records available microphone and system sources with approved processing settings.
- `transcript` covers live or deferred transcription, archived audio, speaker labels and Retry.
- `summary` is opt-in. The Transcript header's Copy and Download actions export only the transcript.

## How a user gets there

Choose **Start meeting recording** in the idle widget's right-click menu, **Start Meeting Recording**
in the menu bar, or **Start Meeting** in the Meetings pane. The first start shows what Viky records
and where the audio and text go. Later starts begin at once until that setup changes. Stop from the
live screen, the widget's right-click menu, or the menu bar. Click the widget animation to pause
or resume. Right-click for Cancel or **Detailed View**, which adds elapsed time, mic mute
and pause controls during capture. The floating transcript window shows the same text over
other apps. Reopen saved meetings from the list or grid in Meetings. Change defaults and manage
remembered speakers in Settings → Meetings.

Settings → Shortcuts lets you assign Start Meeting and meeting mic mute independently. Pause,
Stop & save and Cancel use the dictation keys by default. Switch to Custom to assign separate
meeting keys. The shortcut and menus open the same discard confirmation for the current meeting.
Use Settings → Meetings to change the starting mic state, speaker pickup warning and retained
audio retry preference. Retry still requires confirmation.

## Where it lives

[MeetingCoordinator](../../Sources/VikyVoice/Meeting/MeetingCoordinator.swift),
[MeetingAssembly](../../Sources/VikyVoice/Meeting/MeetingAssembly.swift),
[MeetingEngineFactory](../../Sources/VikyVoice/Meeting/MeetingEngineFactory.swift),
[MeetingStore](../../Sources/VikyVoice/Meeting/MeetingStore.swift),
[MeetingSpeakerStore](../../Sources/VikyVoice/Meeting/MeetingSpeakerStore.swift),
[MeetingStartConsent](../../Sources/VikyVoice/Meeting/MeetingStartConsent.swift) and
[MeetingAppDetector](../../Sources/VikyVoice/Meeting/MeetingAppDetector.swift).

`MeetingAssembly` holds the meeting session, the decoder for speaker turns, the transcript merge and the speaker
passes, so one engine recognizes, merges and labels a whole meeting or Retry.
At launch, `MeetingCoordinator` receives the
[Rust meeting assembly](../../Sources/VikyVoice/Meeting/RustMeetingAssembly.swift).
`MeetingSpeakerPasses` labels a meeting after Stop and rejoins turns that
the live 30-second windows cut. The Rust passes use Engine's `RustMeetingEnhancer`, and labelling leases the speaker
models while it runs.
[MeetingTranscriptProjection](../../Sources/VikyVoice/Meeting/MeetingTranscriptProjection.swift) merges raw
and labelled text for both the live rows and the saved transcript.

[MeetingsPane](../../Sources/VikyVoice/UI/Library/MeetingsPane.swift) chooses the screen and presents
recording consent over the library or an open review. The screens are
[MeetingLibraryView](../../Sources/VikyVoice/UI/Library/MeetingLibraryView.swift),
[MeetingLiveMonitor](../../Sources/VikyVoice/UI/Library/MeetingLiveMonitor.swift),
[MeetingReviewView](../../Sources/VikyVoice/UI/Library/MeetingReviewView.swift) and the floating
[MeetingLiveView](../../Sources/VikyVoice/UI/MeetingLive/MeetingLiveView.swift).
[MeetingNotice](../../Sources/VikyVoice/UI/Library/MeetingNotice.swift) decides which problem, progress
and Retry a saved meeting shows.
[MeetingRecoveryCard](../../Sources/VikyVoice/UI/Library/MeetingRecoveryCard.swift) shows the
error inline and offers Copy error. Each track reports saved audio separately from available
text. “Some text” does not guarantee a complete transcript. In a saved meeting with playable
audio, click a transcript timestamp to listen from that point.

## Recording controls

[MeetingCaptureGate](../../Sources/VikyVoice/Meeting/MeetingCaptureGate.swift) applies pause and mute
before the audio reaches transcription or the archive. Pause freezes the recording timer and
both level displays. Resume continues the recording with the
paused time removed from both tracks. Mute silences the microphone track while Mac audio and the
timer continue. A meeting can start with the microphone muted when that setting is enabled.
Stop & save keeps the captured portion, including when paused. Confirmed discard stops capture and
removes the current take after its inputs and archive have settled.

[MeetingCaptureGate](../../Sources/VikyVoice/Meeting/MeetingCaptureGate.swift) applies the controls
to timestamped PCM before archiving, transcription and speaker labelling in both assemblies.

The recorder shows the transcript alongside the meters for Parakeet and OpenAI Realtime.
For providers that transcribe after Stop it uses the full width for the two meters.
The microphone meter shows everything it hears, including sound from the speakers.
[MeetingPickupDetector](../../Sources/VikyVoice/Meeting/MeetingPickupDetector.swift) compares short
level histories for repeated delayed matches. The warning leaves the recordings intact.
Headphones or mic mute while listening can prevent pickup.

With the MacBook's lid closed, a meeting records another wired microphone when one is connected. Without one it
records Mac audio only and says the lid is why. If the lid closes during a meeting, the microphone track moves to
the other wired microphone. Without one it stays silent until the lid opens, and a notification says so within
10 seconds.

**Others** means Mac audio awaiting individual speaker labels. The speaker model can label
deferred meetings only after primary transcription completes. Microphone speech is assigned to
**You**, including anyone else using that microphone.

**Retry retained audio** replays the retained tracks from the beginning. A cloud retry can
incur another charge. [MeetingLocalRetry](../../Sources/VikyVoice/Meeting/MeetingLocalRetry.swift)
offers an installed local model when the saved processing settings allow the entire pass to
stay on this Mac. The confirmation identifies the speech model and any external destinations
for cleanup and summary. A failed local replay keeps the
original provider and transcript.

## How to prove it

[MeetingPickupTests](../../Tests/VikyVoiceTests/MeetingPickupTests.swift) distinguish delayed
pickup from independent sounds. [MeetingLocalRetryTests](../../Tests/VikyVoiceTests/MeetingLocalRetryTests.swift)
cover the offline route and incomplete audio. [MeetingMonitorTests](../../Tests/VikyVoiceTests/MeetingMonitorTests.swift)
check the two recording layouts and warning visibility.

[MeetingCoordinatorTests](../../Tests/VikyVoiceTests/MeetingCoordinatorTests.swift) drive the consent
and capture lifecycle through synthetic sources.
[RecordingResponsivenessTests](../../Tests/VikyVoiceTests/RecordingResponsivenessTests.swift) hold a
session before its inputs start and assert that the widget stays neutral until capture begins.
[WidgetInteractionTests](../../Tests/VikyVoiceTests/WidgetInteractionTests.swift) checks the
widget menu groups and pauses a synthetic meeting by clicking the animation. The opt-in
[MeetingDeferredHTTPTests](../../Tests/VikyVoiceTests/MeetingDeferredHTTPTests.swift) uses the real
factory with a loopback fake to verify uploads begin only after Stop.
[MeetingRuntimeTests](../../Tests/VikyVoiceTests/MeetingRuntimeTests.swift) run scripted audio through both
assemblies: a lost source, Stop during setup, Retry from archives, deletion during Retry, and a speaker turn
rejoined across a window edge.
The same suite verifies that queued audio from a pause or mute stays out of playback and transcript
output, and that confirmed discard removes only the paused take.
[MeetingCaptureGateTests](../../Tests/VikyVoiceTests/MeetingCaptureGateTests.swift) exercise packet
boundaries and track alignment when pause and mute overlap.
[MeetingAdmissionTests](../../Tests/VikyVoiceTests/MeetingAdmissionTests.swift) end a meeting or a replay
while the Rust coordinator still holds one of its models and check that no input opens afterwards.
[MeetingLiveTranscriptTests](../../Tests/VikyVoiceTests/MeetingLiveTranscriptTests.swift) check that both
merges order live and saved text the same way.
[MeetingSummaryTests](../../Tests/VikyVoiceTests/MeetingSummaryTests.swift) covers consent,
independent readiness, persistence and source invalidation.
[MeetingRecoveryTests](../../Tests/VikyVoiceTests/MeetingRecoveryTests.swift) covers crashes, sources
lost during setup, quitting during Stop, interrupted Retry, silent sources and a full disk at launch.
[MeetingStartConsentTests](../../Tests/VikyVoiceTests/MeetingStartConsentTests.swift) exercise widget
menu actions, consent, and safe start errors with synthetic sessions.
[MeetingSpeakerMemoryTests](../../Tests/VikyVoiceTests/MeetingSpeakerMemoryTests.swift) run
deferred meetings through setting changes, a later model install and a relaunch, and check which voices are
matched and stored. [MeetingNoticeTests](../../Tests/VikyVoiceTests/MeetingNoticeTests.swift) check the notices
and Retry for every combination of saved state.
[MeetingDiagnosticsTests](../../Tests/VikyVoiceTests/MeetingDiagnosticsTests.swift) feed an echoed
transcript and a credential URL through every failure and check that neither is saved nor shown.
[MeetingStudioPaneTests](../../Tests/VikyVoiceTests/MeetingStudioPaneTests.swift) mount the screens at the
minimum window width and a wide one, and check that the live transcript follows new turns.
[MeetingAppDetectorTests](../../Tests/VikyVoiceTests/MeetingAppDetectorTests.swift) cover which
processes count as a call app, from synthetic process lists.

## Gotchas

- "Detect call apps" is off by default. It only notifies, when a known call app is producing audio
  output, and never starts a recording. Teams plays call audio from a helper process, which counts as
  Teams. Helpers are matched by exact bundle ID, so add one only after observing it in a live call.
- The confirmation is remembered as a hash of the whole setup: sources, microphone, provider, model,
  endpoint, key slot, uploads, cleanup, summary and speaker memory. Add any new setting that changes
  what is captured or sent to `MeetingStartConsent`. The open sheet keeps the route it displays.
  Changing speaker memory refreshes the notice and requires a new confirmation. A custom endpoint
  with credentials in its URL asks every time.
- A pass after Stop matches and stores voices only if the meeting was started with speaker memory on and
  the setting is still on. A meeting saved without that choice counts as off. With memory off, the meeting
  still gets its own speaker labels.
- [MeetingDiagnostics](../../Sources/VikyVoice/Meeting/MeetingDiagnostics.swift) writes every saved or shown
  meeting error in the app's own words. Provider and engine messages can repeat the transcript or an
  endpoint's credentials. Saved text it does not recognize, including text from older versions, shows as
  an unidentified problem, so add new status text to `MeetingStatusText`.
- A truncated source can mean lost capture or failed transcription. The notice says the recording ended
  early only when the saved error names a capture failure.
- Audio levels arrive many times a second. Only the level view may read them. A screen that reads a
  level redraws the whole transcript on each one.
- The coordinator holds which meeting is open, so it stays open after a visit to another pane. A new
  recording becomes the open meeting.
- Retry appears only while audio is kept and the captured route can replay it.
- Start snapshots the approved route. Live Parakeet and explicit Realtime stream during capture.
  Deferred routes require separate CAF archives and send bounded windows after Stop. Archive loss
  stops deferred capture. Interrupted work requires explicit Retry with the selected replay provider.
- A meeting reads its provider key once, when its session is built, and uses it for validation, both
  lanes and live speaker turns. The check before consent and the pass after Stop read it separately.
- Stop or Cancel can arrive before a meeting starts, and on the Rust engine while a meeting or Retry waits
  for its models. The meeting is saved as cancelled, or the Retry leaves the saved one unchanged. The models
  already held are released and no input opens. On both engines a
  [LeasedMeetingSession](../../Sources/VikyVoice/Meeting/LeasedMeetingSession.swift) serves one meeting or
  Retry and keeps its first result.
- Raw live segments stay separate from labelled text until the meeting settles. If the merge fails, the raw
  words are saved, the error is shown, and labels wait for the pass after Stop.
- Live transcript segments are saved as they arrive, so a crash keeps them even when no audio was
  archived. At most one save runs while the latest waits, so a slow disk does not build a queue.
  Retry keeps saved text visible during processing. It changes the saved meeting only after
  every source replays, and holds that meeting's label pass and summary until it ends.
- A meeting shows as recording, and opens the live transcript window, only on the engine's recording
  event. One that loses every source while preparing is saved without either.
- If an input fails, its warning and Stop stay visible over unrelated errors. A later speech service
  failure on that input cannot clear the warning. A pending approval still takes priority.
- When the engine ends a live or deferred meeting itself, the meeting is saved and capture released as
  for Stop, including during startup.
- Quitting before capture begins cancels the start and removes the empty meeting.
- A source that delivered only silence does not hold back labels, cleanup or the summary of the source
  that spoke. A source that failed does, even if it never delivered audio.
- Cleanup applies only when every chunk passes, and a summary waits for it. The time allowed for the
  whole pass grows with the number of chunks, and the first failed chunk ends the pass.
- Speaker IDs define identity and names are display labels. Rename rejects ambiguous labels within
  appearances and conflicts between remembered voiceprints. Existing names can appear in separate
  meetings where they remain unambiguous. Early edits must merge the speaker store on disk first.
- Summary records are stored beside the transcript and carry a source hash. Changing transcript or
  speaker labels makes existing summary text stale. Regenerate explicitly.
