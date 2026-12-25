# Viky Voice

Delivery: direct to main.

## North star

Make dictation quick to start and dependable to finish for macOS users who want their words
where they are working. Keep on-device routes usable and make capture, delivery and data retention
visible. Preserve the user's choices when models, windows or settings change.

## Working here

- Use arm64 macOS with a Swift 6.2 or newer toolchain. The app deployment target is macOS 15.
  Keep the matching Engine checkout at `../viky-engine`, including for branch worktrees.
  `heavy` is the maintainer's limiter for heavy jobs on one machine; without it, drop the prefix.
  Run `heavy -- make bridge` from Voice before invoking SwiftPM directly. `make build`,
  `make test` and the bundle build prepare it automatically.
- Run `heavy -- make check` for the Swift, test and static gates. See the [testing contract](test/TESTING.md)
  before running a focused test, enabling model fixtures or mounting a view. Install SwiftLint 0.65
  and ShellCheck for the local gate. The baselines cover existing comments, file lengths,
  preference access, scheduler waits and test windows.
- This repository is public. Keep private names and maintainer notes out of files and commit messages.
  Plans, specs and research stay in the ignored `docs/plans`, `docs/specs` and `docs/research`.
- Run `heavy -- make studio-check` to build Viky Widget Studio in a temporary folder and check its
  renders. Set `VIKY_SNAPSHOTS` to a folder to keep the images. `make studio` opens the preview and
  deletes the build when it quits.
- Run `heavy -- make site` to check and build the [website](docs/features/website.md).
  `make site-publish` deploys it to the public address, so run it only when asked.
- Read the [feature map](docs/features/README.md) to find owners, entry points and behavior proofs.
  Read [build and release notes](docs/build-and-release.md) before signing, packaging or changing the
  update feed.
- The process is `VikyVoice`, the menu-bar app is Viky Voice and the bundle is `Viky-voice.app`.
  [main.swift](Sources/VikyVoice/main.swift) starts a bare AppKit application. SwiftUI views mount
  in custom windows and panels. Initialize `NSApplication.shared` before using `NSApp`.
- [HostedPagesView](Sources/VikyVoice/UI/Kit/HostedPagesView.swift) and
  [HostedPagesCoordinator](Sources/VikyVoice/UI/Kit/HostedPagesCoordinator.swift) pre-warm unvisited
  main-window pages when quiet and keep left pages mounted after resetting transient state and
  scroll position (tearing down only live meetings or active sheets/popovers). Pages conform to
  `MainWindowPage`, use `.onPageAppear` / `.onPageHidden` / `.pageTask`, and never call system,
  disk or Keychain APIs directly (enforced by `scripts/check-swift-source.py`); shared off-main
  owners hold the last known answers. Look changes drop hidden copies and rebuild them when quiet,
  and closing the window releases all hosted pages.
- One settings schema serves the UI, coordinators and MCP. Read
  [SettingsKeys and SettingsDefaults](Sources/VikyVoice/Support/SettingsSchema.swift) when changing a
  preference. Use the existing storage keys and defaults.
- Themes are defined in [UI/Theme](Sources/VikyVoice/UI/Theme/Theme.swift) and
  [WidgetTheme](Sources/VikyVoice/Support/WidgetTheme.swift); to add a theme, add an `AppTheme` case
  with its palette, typography, metrics, motion and widget entries. SwiftLint rejects raw colors,
  `.system(` fonts and numeric corner radii outside `UI/Theme/`, `UI/Kit/` and widget theme files.
- Use isolated data and key fixtures for checks. A build or test needs no release credentials,
  running app, installed models, global hotkey or microphone access.
