# Viky Voice testability contract

Find feature entry points, proof cases and owners in the [feature map](../docs/features/README.md).

## Unit and integration

The Swift Testing suites are in [Tests/VikyVoiceTests](../Tests/VikyVoiceTests/). Put the matching
Engine branch in a sibling checkout named `viky-engine`. SwiftPM loads both the Engine root and
its `Bindings/Swift` package from that checkout. If your worktree manager puts the repositories
under different parents, use a sibling pair for builds and tests.

Use arm64 macOS with Swift 6.2 or newer, Xcode, Python 3 and a Rust toolchain with the
`aarch64-apple-darwin` target. `heavy` is the maintainer's limiter for heavy jobs on one machine;
without it, drop the prefix. From the Voice root, run `heavy -- make bridge` before direct
SwiftPM commands such as `swift package resolve` or `swift test`. This calls
`../viky-engine/scripts/build-rust-bridge.sh` to prepare
`Bindings/Swift/Artifacts/VikyBridge.xcframework` in the Engine checkout. The script reuses a
current artifact. `make`, `make build`, `make run`, `make test`, `make check` and `build.sh`
prepare it automatically.

Run `heavy -- make check` for direct dependency imports, Swift and ShellCheck lint, formatting,
static configuration and the serial Voice suite. Run a focused suite with
`swift test --force-resolved-versions --filter <Suite>`. Use `--skip-build` only if the current
test bundle is already built. Direct test filters can run concurrently unless the selected
fixtures share a process-wide resource.

`make check-swift-imports` checks import declarations against SwiftPM's source inventory and direct
target and product edges. Declare a package module on every target that imports it, including tests.
The [source check](../scripts/check-swift-source.py) discovers available system modules with the
selected macOS SDK and Swift toolchain in an isolated compiler process. Run
`make test-swift-imports` to exercise SDK imports, package dependency boundaries, and bridge
prerequisite ordering.
`make check-static` lints the shell scripts and the feed. It also fails on a Markdown link to a file
that is not in the repository and on a home folder path in any file.
`make check-swift-lint` uses the Swift toolchain's parser to recognize suppression comments and
compares the current SwiftLint findings with the committed baseline. It fails on a new finding,
including another copy of a frozen line. It also fails when the baseline freezes a finding the
source no longer has. Remove those rows in the same change. A file above 1000 lines keeps its
frozen limit in the source check. The check fails when the file grows past that limit, shrinks
below it or no longer exists. Lower or remove the limit in the same change.

## macOS SwiftPM test host

- **Launch and doctor.** Run `swift --version` and `heavy -- make bridge` from the Voice root,
  then run `swift test --force-resolved-versions --filter RecordingResponsivenessTests`.
  The SwiftPM helper opens a test-host panel and reports readiness through the test's start and
  first-audio events. This path does not start the installed app or register global hotkeys.
- **Seed and reset.** [TestDataRoot](../Tests/VikyVoiceTests/TestFixtures.swift) resolves the process
  temp root. `IsolatedStore` gives each fixture its own sidecars. Use `IsolatedSettings()` on tests
  or suites that write pipeline preferences. It scopes each case to a unique suite under the test
  root across suspension, and its teardown removes the suite. `SettingsScratch` can undo overrides
  earlier within a single case. For mounted SwiftUI views, pass the fixture via
  `.defaultAppStorage(defaults)` where the view reads environment-backed settings.
- **Auth.** [Keychain](../Sources/VikyVoice/Storage/Keychain.swift) defaults to refusal in test
  hosts. Inject `InMemoryKeychain` using `Keychain.$backend.withValue` around calls that need
  keys. Pass a test backend explicitly to independent tasks. A SwiftUI lifecycle task does not
  automatically inherit the test's task-local value.
- **Fixtures.** Dictation and meetings inject synthetic PCM and session boundaries. Meeting
  archives use synthetic CAF data and their actual filesystem code. The optional meeting HTTP
  fixture uses a local loopback endpoint with dummy credentials. MCP integration creates a
  test-owned loopback listener and in-memory bearer token. Tests do not require a paid provider.
- **Routes and handles.** Use the named test suites in the feature map. The harness asserts
  mounted AppKit layer colors, state transitions and persisted outputs. It has no installed-app
  accessibility driver or end-user deep-link harness.
- **Run and artifacts.** For a reproducible mounted-widget receipt, use
  `swift test --skip-build --no-parallel --filter RecordingResponsivenessTests > /tmp/viky-voice-widget-test.log 2>&1`
  after building. The log gives the tested states and assertions. Capture revision and flags beside
  it. Test audio and sidecars are temporary fixtures, not retained recordings.
- **Cleanup.** The helper owns and closes panels and loopback listeners. Fixtures remove their own
  sidecars and scoped preferences. If interrupted, stop the command's owned process group before
  removing its named process test root. Keep the receipt log. Never clean up by app process name.
- **Invisible, silent, isolated test host.** [TestWindowGuard](../Tests/VikyVoiceTests/TestWindow.swift)
  installs in the test target before tests run and:
  - caps every window, sheet, alert, popover, child window and panel opened by the test process to
    `alphaValue <= 0.01` with `.none` animation behavior (`orderFrontImperceptibly()` and the
    `test_window_order_front` lint rule still apply), verifying `expectNoVisibleWindows` at teardown
    so any window above alpha `0.05` fails naming the window;
  - silences unhandled-key alert beeps (`NSResponder.noResponder(for:)`), `NSSound.play()`, and
    `AVAudioPlayer` output volume, while `SilentFileAudioPlayer` backs `LibraryPlaybackController`
    tests so no audio hardware output queue is opened;
  - blocks and fails the calling test by name if any test attempts to post real keystrokes
    (`Paster.postKeystrokeHandler`), write `NSPasteboard.general`, activate apps
    (`NSRunningApplication.activate` / `NSApplication.activate`), or open URLs/Finder
    (`NSWorkspace.open`). Private named pasteboards stay unaffected.
  Hover tests that drive synthetic pointer events wrap their check in
  `TestCursorVisibility.withVisibleCursor` so a hidden system cursor does not drop SwiftUI hover
  delivery.

## Opt-in fixtures

Run each against a current test bundle and keep the default gate free of these environment flags.

| Fixture | Command and constraint |
| --- | --- |
| Native text editing | `VIKY_INPUT_FIX_UI=1 heavy -- swift test --skip-build --no-parallel --filter PersonalizationTextEditingTests`. Mounted TextKit uses a private pasteboard. |
| Deferred meeting HTTP | `VIKY_PHASE3_HTTP=1 heavy -- swift test --skip-build --no-parallel --filter MeetingDeferredHTTPTests`. Loopback only. |
| Widget timing | `VIKY_WIDGET_TIMING=1 heavy -- swift test --skip-build --no-parallel --filter RecordingResponsivenessTests`. Run history timing separately with `VIKY_HISTORY_TIMING=1 heavy -- swift test --skip-build --no-parallel --filter firstRecordingWithExistingHistory`. |
| Local STT | Set `VIKY_LOCAL_STT_AUDIO` to isolated 16 kHz mono synthetic speech, `VIKY_LOCAL_STT_MODEL` to the model ID, and `VIKY_LOCAL_STT_MODEL_DIRECTORY` to the fixture model folder. WhisperKit may also need `VIKY_LOCAL_STT_TOKENIZER_BASE` for preseeded tokenizers. Run `heavy -- swift test --skip-build --filter LocalSTTIntegrationTests`. The assertions check words and report cold and warm timings. |
| Local text runtime | Set `VIKY_LOCAL_TEXT_QWEN` to the approved fixture GGUF, optionally `VIKY_LOCAL_TEXT_FOREIGN_VOCAB` to another fixture. Run `heavy -- swift test --skip-build --no-parallel --filter LocalTextRuntimeTests`. Shared llama instances must unload before the helper exits. |
| Cold local text setup | Run `VIKY_LOCAL_TEXT_COLD_CHECK=1 heavy -- swift test --skip-build --filter MeetingSummaryToggleTests`. Rerun in a fresh helper with `VIKY_TOGGLE_PRIMED=1` for the primed case. Run `VIKY_LOCAL_TEXT_COLD_CHECK=1 heavy -- swift test --skip-build --filter LocalTextRuntimeInitializationTests` separately. Native runtime initialization is process-global. |

## Saved data across versions

[`ParityReopenTests`](../Tests/VikyVoiceTests/ParityReopenTests.swift) seeds recordings, meetings,
speakers, snippets and transformations, then reopens them in one run. To check that two versions of
the app read each other's files, run it in a separate process for each step, with both checkouts
containing the same test source and their own matching Engine:

1. Create an empty root with `mktemp -d "${TMPDIR%/}/viky-reopen-XXXXXXXX"`. The test refuses any
   other location.
2. Set `VIKY_REOPEN_ROOT` to it and run `heavy -- swift test --force-resolved-versions --no-parallel
   --filter ParityReopenTests` with `VIKY_REOPEN_PHASE=seed` in the first checkout, `update` in the
   second and `verify` in the first.
3. Repeat with a new root and the checkouts swapped.

The test leaves the roots in place for inspection. Preferences, model receipts and cloned voices need
separate checks.

## Not covered

The macOS AppKit target has no supported installed-app driver in the test playbooks. The host
suite covers rendered components and injected production routes. It does not prove system TCC,
global event delivery, microphone or system capture, release signing or actual provider replies.
Use separate explicit authorization and an isolated target for any of those checks.
