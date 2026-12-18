# Build, signing and release

- `make run` starts the bare debug binary. It lacks a bundle identifier, so Sparkle stays inert and
  notifications fall back to stderr. Use a bundled build for update QA.
- `make app` builds and assembles the signed bundle. Set a stable `SIGN_IDENTITY` in the local
  `.env` when you need test grants to survive rebuilds. TCC and Keychain ACLs are tied to the
  signature. The ad-hoc branch omits hardened runtime because library validation would reject
  the embedded ad-hoc frameworks.
- [build.sh](../build.sh) signs Sparkle's helpers and the nested Sparkle and llama frameworks
  before the outer bundle. Use `--deep` for verification only. `make dmg` handles Developer ID
  notarization and stapling when `NOTARY_PROFILE` is set. Apple's notarization tool takes a DMG,
  ZIP or package.
- `make install` terminates the current app before replacing and verifying the bundle. Finish
  any active dictation first. `ditto` merges directories. If a framework version changes its
  internal layout, use a clean replacement so stale files cannot invalidate the signature.
- [scripts/release.sh](../scripts/release.sh) drives release preflight, DMG, appcast, GitHub asset
  upload and feed deployment. It expects a version bump and release HTML already prepared.
  Sparkle compares the commit count in `CFBundleVersion`. The untracked releases archive is
  recoverable from the rolling GitHub `updates` release. Appcast generation rewrites all enclosure
  URLs to that common asset prefix.
- Keep the exact pins in [Package.swift](../Package.swift) deliberate. WhisperKit's release pin
  avoids unstable branch builds. The pre-1.0 MCP SDK and FluidAudio pins avoid API drift.
  Sparkle's pin includes security and dockless update-window fixes. The checksum pins the tested
  binary llama runtime.
