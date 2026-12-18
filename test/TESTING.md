# Viky Voice testability contract

Find feature entry points, proof cases and owners in the [feature map](../docs/features/README.md).
Use the [Rust migration parity checklist](RUST-PARITY.md) to trace v1 workflows and candidate checks.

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

## Paired Voice persistence reopen

[`ParityReopenTests`](../Tests/VikyVoiceTests/ParityReopenTests.swift) with neither
`VIKY_REOPEN_*` variable set seeds and reopens synthetic data in one checkout. For a paired
receipt, run the three phases in fresh SwiftPM test processes on each of two scratch roots.
The first build writes the fixture, the second build verifies it and edits the existing records,
and the first build reopens the edited fixture. Start a fresh root for each direction or retry.

Use disposable Voice checkouts with their own matching `../viky-engine` siblings. Set
`original_voice` to the absolute path to Voice `c8fe6dd` with Engine `2e34fb8`, and
`candidate_voice` to the absolute path to the integrated Voice candidate with the matching
Engine candidate. Both checkouts need the same test source. Copy it from the committed candidate
into the disposable original checkout, without changing its manifest or product sources.

```sh
(
    set -eu
    test "$(git -C "$original_voice" rev-parse HEAD)" = c8fe6dd0fb62b7c7565a061178ad6a6ced149ebf
    test "$(git -C "$original_voice/../viky-engine" rev-parse HEAD)" = 2e34fb80014da0fdf408b37e83276d16673bf081
    fixture=Tests/VikyVoiceTests/ParityReopenTests.swift
    test ! -e "$original_voice/$fixture"
    test ! -L "$original_voice/$fixture"
    git -C "$candidate_voice" show "HEAD:$fixture" > "$original_voice/$fixture"
    cmp "$original_voice/$fixture" "$candidate_voice/$fixture"

    (cd "$candidate_voice" && heavy -- make bridge)

    reopen() (
        cd "$1"
        printf 'Phase %s, scratch root %s\n' "$2" "$3"
        printf 'Voice %s\n' "$(git rev-parse HEAD)"
        printf 'Engine %s\n' "$(git -C ../viky-engine rev-parse HEAD)"
        VIKY_REOPEN_PHASE="$2" VIKY_REOPEN_ROOT="$3" heavy -- swift test \
            --force-resolved-versions --explicit-target-dependency-import-check error --no-parallel \
            --filter ParityReopenTests
    )

    original_root=$(mktemp -d "${TMPDIR%/}/viky-reopen-XXXXXXXX")
    candidate_root=$(mktemp -d "${TMPDIR%/}/viky-reopen-XXXXXXXX")
    reopen "$original_voice" seed "$original_root"
    reopen "$candidate_voice" update "$original_root"
    reopen "$original_voice" verify "$original_root"
    reopen "$candidate_voice" seed "$candidate_root"
    reopen "$original_voice" update "$candidate_root"
    reopen "$candidate_voice" verify "$candidate_root"
)
```

Keep the output with all four revisions. Each invocation must report one passing
`reopensVoiceStores` test. The assertions cover recording identity and edited text, readable
recording and meeting audio, meeting metadata and raw and edited segment identities, remembered
speaker identity and embedding, and snippet and transformation data. Preferences used to direct
audio into scratch are scoped to each test. App preferences across processes, model receipts,
cloned voices and the installed-app rollback need separate evidence. Paired mode leaves both
scratch roots for inspection. After reviewing the output, remove only the two named scratch
roots and the copied test source from the disposable original checkout.

## Not covered

The macOS AppKit target has no supported installed-app driver in the test playbooks. The host
suite covers rendered components and injected production routes. It does not prove system TCC,
global event delivery, microphone or system capture, release signing or actual provider replies.
Use separate explicit authorization and an isolated target for any of those checks.
