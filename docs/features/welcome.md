# Welcome tour

Show a new user what Viky Voice does in one window: Viky asks, and the user does each thing for real.

## Sub-features

- `steps` go through a hello, the microphone, a first dictation, typing at the cursor, a rewrite,
  what else the app does and the look.
- `practice` returns real dictations to the tour. They are never saved to recordings, history or
  usage. While another app is in front, dictation works as usual instead of going to the tour.
- `skip` ends the tour from every step, including the first.
- `login` is the switch on the last step that opens Viky at login. It starts on for a new user. Skipping
  the tour leaves the setting alone.

## How a user gets there

A first launch opens the tour. It takes the place and size of the main window, replaces it when it
is open, and gives both back on closing. The step is saved in `onboardingStep`, so closing the window
or restarting the Mac resumes at the same place. Opening the app again while it runs brings back an
unfinished tour. The menu bar still opens the main window.

`Skip` and the last step both mark the tour completed and open the main window. The tour then never
opens by itself again. General in settings has `Replay`, and leaving a replay returns to the page it
was started from.

## Where it lives

- [WelcomeWindowController.swift](../../Sources/VikyVoice/UI/Welcome/WelcomeWindowController.swift) —
  where the window opens, what closes it and where the user lands.
- [WelcomeModel.swift](../../Sources/VikyVoice/UI/Welcome/WelcomeModel.swift) — steps, resuming, what
  each step waits for, and practice dictation.
- [WelcomeSteps.swift](../../Sources/VikyVoice/UI/Welcome/WelcomeSteps.swift) and
  [WelcomeSheetView.swift](../../Sources/VikyVoice/UI/Welcome/WelcomeSheetView.swift) — the steps, and
  the shortcut and cloud-key sheets.
- [PracticeDictation.swift](../../Sources/VikyVoice/Engine/PracticeDictation.swift) — a dictation whose
  words go to the tour instead of the cursor and the archive.

## How to prove it

- [WelcomeModelTests.swift](../../Tests/VikyVoiceTests/WelcomeModelTests.swift) and
  [WelcomeWindowTests.swift](../../Tests/VikyVoiceTests/WelcomeWindowTests.swift) — steps, resuming,
  skipping, replaying, permissions, model download, one window at a time and contrast across all
  sixteen looks.
- [PracticeDictationTests.swift](../../Tests/VikyVoiceTests/PracticeDictationTests.swift) — practice
  leaves nothing behind.
- [WelcomeRenderTests.swift](../../Tests/VikyVoiceTests/WelcomeRenderTests.swift) — opt-in renders
  (`VIKY_WELCOME_RENDERS`) of every step in the default looks and four window sizes.

## Gotchas

- A saved step this version does not know starts the tour at its first screen.
