# Local models and voice

Prepare and run on-device models, and play speech with the chosen voice.

## Sub-features

- `models` downloads, prepares and removes speech, speaker and text models.
- `voices` selects speech providers and voices, samples output and manages local cloned voices.

## How a user gets there

Use Settings → Transcription, Meetings or Voice. Use local text model rows in transformation or
meeting settings. Active spoken replies can be stopped from the menu bar or widget.

## Where it lives

[ModelProvisioners](../../Sources/VikyVoice/Engine/ModelProvisioners.swift),
[ModelLifecycle](../../Sources/VikyVoice/Engine/ModelLifecycle.swift),
[PocketTTSCloner](../../Sources/VikyVoice/Engine/PocketTTSCloner.swift),
[LocalModelStore](../../Sources/VikyVoice/Transcription/LocalModelStore.swift),
[LocalTextModelStore](../../Sources/VikyVoice/Transform/LocalTextModelStore.swift),
[SpeechCoordinator](../../Sources/VikyVoice/Engine/SpeechCoordinator.swift),
[VoiceSampleRecorder](../../Sources/VikyVoice/UI/Settings/VoiceSampleRecorder.swift) and
[VoiceSettingsView](../../Sources/VikyVoice/UI/Settings/VoiceSettingsView.swift).

## How to prove it

[ModelDeletionGuardTests](../../Tests/VikyVoiceTests/ModelDeletionGuardTests.swift) and
[ModelPreparingNoticeTests](../../Tests/VikyVoiceTests/ModelPreparingNoticeTests.swift) use
fake provisioners and keyed warm-ups to exercise native ownership boundaries.
[ModelProvisionersTests](../../Tests/VikyVoiceTests/ModelProvisionersTests.swift) checks that Voice
and Engine resolve existing curated and custom WhisperKit installs from the same cache folders.
[ModelLifecycleTests](../../Tests/VikyVoiceTests/ModelLifecycleTests.swift) drives downloads,
badges, deletion, cloning and memory pressure through the Rust coordinator with fixture models.
[ModelUseTests](../../Tests/VikyVoiceTests/ModelUseTests.swift) checks that a model stays leased until
cancelled work stops and that a refused lease never reaches the provider.
[VoiceAssemblyTests](../../Tests/VikyVoiceTests/VoiceAssemblyTests.swift) calls the production Rust launch factory in an
isolated test process and checks that a dictation lease blocks deletion through the shared store. It also
exercises deletion during Retranscribe and meeting Retry.
[SpeechCoordinatorTests](../../Tests/VikyVoiceTests/SpeechCoordinatorTests.swift) drives speech
requests and stop through fake adapters. Follow the [testing contract](../../test/TESTING.md)
for isolated real-weight opt-ins.
[VoiceSampleOwnershipTests](../../Tests/VikyVoiceTests/VoiceSampleOwnershipTests.swift) dismisses a clone
sample at each point of its recording, then checks its file, the next sample, meetings, listening and quit.
It also checks a late microphone loss from an earlier take, a key released while a failed sample shuts down, and
accepted and declined quits with a finished sample, a save in progress or a deletion that hangs, and the
launch sweep of a sample that quit left behind.
[VoiceSettingsRaceTests](../../Tests/VikyVoiceTests/VoiceSettingsRaceTests.swift) checks that mounting
Voice settings never overwrites valid external voice choices, ignores late provider voice lists after a
switch, stops only its own preview when hidden while leaving MCP speech playing, and keeps
`VoiceSampleRecorder` ownership across duration reads.

## Gotchas

- Each clone sample has an ID from the moment the user presses Record. Pass it to start, finish and cancel, so
  a late call cannot touch the next sample. `VoiceSampleRecorder` keeps that ID active across the post-stop
  duration read and discards the temporary file if dismissed or superseded before it completes. Cancel deletes
  the recording. Finish hands the file to the caller, which deletes it after cloning. Samples never reach
  transcription or history.
- `VoiceSettingsView` applies default models and voices only from user picker actions so external updates
  (such as MCP `set_voice`) remain intact. It reads provider keys and voice catalogs off the main thread,
  owns its preview and async request tasks, and on hide or disappear stops only a preview it started without
  interrupting unrelated MCP speech.
- [VoiceSampleFiles](../../Sources/VikyVoice/Engine/VoiceSampleFiles.swift) tracks every recorded sample until it is
  deleted, including one the sheet is previewing or cloning. Write and delete samples through it. `discard`
  returns before the file is gone, because deletion runs off the main actor and a stalled volume must not freeze the
  app. An accepted quit refuses new saves, deletes what is tracked and waits up to 5 seconds for saves and deletions
  still running. A save that ends after that is deleted while the process lives. A declined quit keeps a finished
  sample. Files the user chose are never tracked.
- After a crash or stalled deletion, [AppDelegate](../../Sources/VikyVoice/AppDelegate.swift) can remove leftover
  samples at launch. In the current recordings folder it removes only regular files older than an hour with
  the exact name `<UUID>-inprogress.m4a`. It skips symbolic links and directories. A sample can remain if the
  folder changed or the volume is offline. A second app instance using the same folder can remove an open
  preview older than an hour.
- [LocalModelPaths](../../Sources/VikyVoice/Support/LocalModelPaths.swift) uses Engine’s WhisperKit
  provisioner to resolve model folders for Voice’s persisted IDs and existing cache layout.
- [ModelStores](../../Sources/VikyVoice/Engine/ModelStores.swift) builds the speech, voice, text, speaker and
  cloned-voice stores on one `ModelLifecycle`. Each store's `shared` reads the instance the app launched with,
  which cannot change afterwards. Reading a `shared` store before launch picks the Swift stores, and launching
  another assembly then traps. Never create a second Rust coordinator, because each tracks only its own leases.
- The Swift lifecycle takes no leases. Only the store's own checks stop a deletion there, and none covers a voice
  that is speaking or cloning. The Swift cloner also keeps its own model, which memory pressure does not unload.
- On the Rust engine, local recognizers, voices, meetings and speaker passes take a model lease before
  each use and fail when it is refused. [ModelUse](../../Sources/VikyVoice/Engine/ModelUse.swift) carries the
  lease in a task-local value, so a provider task keeps it after its stream is cancelled. A detached task
  does not inherit it, and a task that never ends would block deletion forever.
- [main.swift](../../Sources/VikyVoice/main.swift) calls
  [VoiceAssembly.rustForLaunch()](../../Sources/VikyVoice/Engine/VoiceAssembly.swift).
  The Rust assembly builds the stores, dictation, listening, speech and meetings
  with one model lifecycle. `VoiceAssembly.swift()` is the migration tests'
  Swift reference. The launch factory configures the `RustDictationRuntime` microphone queue size
  and audio budgets.
- A route's `directory` is the folder its provisioner deletes. `root` can hold several models, so
  locking it would block unrelated ones. Whisper shares one memory cache, so its unload covers the
  folder of every variant.
- Core ML compiles cold models for the Neural Engine. A cached load depends on bundle identity
  and macOS build. A cold compile can outlast the widget's normal startup, so the Preparing model
  notice belongs to the selected load. The Swift test helper has its own identity.
- Hold native model claims through queued and running work and teardown. Unload on idle critical
  pressure, and only rewarm on return to normal. llm runtime models must unload before process exit.
  The quit deadline can decline termination and reopen admission while native teardown finishes.
- Hugging Face may return 401 for a missing repository or a private one. Kokoro English G2P assets
  live in FluidAudio's shared cache. Remove only the required individual files, not its shared
  lexicon folder.
