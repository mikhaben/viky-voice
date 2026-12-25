# History and personalization

Keep previous takes recoverable and let the user tailor their text and hints.

## Sub-features

- `history` lists and retranscribes saved takes and applies retention and deletion preferences.
- `personalization` manages snippets, transformation presets, the shared vocabulary and About you.

## How a user gets there

Open Recordings to view, copy or retranscribe a take. The copy button offers Transcript and
Transformed choices when both texts are available. Open the Snippets or Transformations pane to
edit saved entries. Settings → Personalization owns vocabulary and About you. Settings → API Keys
and the transformation editor's key-repair sheet save provider keys to Keychain on Return, focus
loss or pane change and run a read-only check that reports Checking, Key works, Key rejected or
Couldn't check without discarding the saved key; a failed Keychain write keeps the field dirty and
leaves the repair sheet open with Cancel and Retry.

## Where it lives

[Store](../../Sources/VikyVoice/Storage/Store.swift),
[StoreLoadRecovery](../../Sources/VikyVoice/Storage/StoreLoadRecovery.swift),
[RecordingsPane](../../Sources/VikyVoice/UI/Library/RecordingsPane.swift),
[APIKeyRepairRow](../../Sources/VikyVoice/UI/Settings/APIKeyRepairRow.swift),
[SharedVocabulary](../../Sources/VikyVoice/Support/SharedVocabulary.swift),
[PersonalizationSettingsView](../../Sources/VikyVoice/UI/Settings/PersonalizationSettingsView.swift) and
[LLMClient](../../Sources/VikyVoice/Transform/LLMClient.swift).

## How to prove it

[StorePersistenceTests](../../Tests/VikyVoiceTests/StorePersistenceTests.swift) put healthy and
corrupt sidecars in an isolated directory and check saved bytes across both failure directions.
[PersonalizationTextEditingTests](../../Tests/VikyVoiceTests/PersonalizationTextEditingTests.swift)
mounts the actual text fields with a private pasteboard and checks edits, undo, redo and persistence.
[GlassWindowHoverTests](../../Tests/VikyVoiceTests/GlassWindowHoverTests.swift) checks mouse-move
delivery through the shared window without displaying it.
[TakeHistoryTests](../../Tests/VikyVoiceTests/TakeHistoryTests.swift) drive takes through failed
audio writes, pauses and save failures, then check the history row and its note.
[TransformationRequestTests](../../Tests/VikyVoiceTests/TransformationRequestTests.swift) count the
requests a stalled or disconnecting loopback server receives.
[APIKeyRowTests](../../Tests/VikyVoiceTests/APIKeyRowTests.swift) and
[LibraryThemeStateTests](../../Tests/VikyVoiceTests/LibraryThemeStateTests.swift) cover API key
persistence across pane switches, read-only key verification, in-place key repair during
transformation tests, playback errors and damaged-store recovery notices.

## Gotchas

- History and dictation settings load and flush independently. A failed corruption backup blocks
  only that file group. Keep per-record decode failures distinct from unreadable whole files.
  Writer generations prevent an older snapshot from overwriting a newer one. Quit flushes
  completed work before settling active work.
- A take whose audio could not be saved keeps its words in history with a note saying so. A take
  with neither words nor audio leaves no row. Each problem adds to the note. It never replaces one.
- Removing all data deletes the data folder while the app runs. The next saved item recreates it.
  Quitting with nothing to save leaves it absent.
- TextKit 2 can undo visible text without posting the change notification the binding needs.
  [PlainTextEditor](../../Sources/VikyVoice/UI/PlainTextEditor.swift) uses TextKit 1. The native
  adoption test owns the editor rule.
- The vocabulary migration retains both legacy raw values and preserves first-seen terms.
  About you uses the existing context key and applies to dictation. A changed provider or local-first
  row should never rewrite saved selections merely because the display order changed.
- A transformation is sent once. A provider may have accepted a request that timed out, so sending
  it again could bill twice.
- Failed transformations still deliver the raw transcript. Gap markers survive accepted transforms.
  Some custom model families reject otherwise standard temperature or thinking parameters.
