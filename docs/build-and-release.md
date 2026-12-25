# Build, signing and release

- `make run` starts the bare debug binary. It lacks a bundle identifier, so Sparkle stays inert and
  notifications fall back to stderr. Use a bundled build for update QA.
- `make app` builds and assembles the signed bundle. Set a stable `SIGN_IDENTITY` in the local
  `.env` when you need test grants to survive rebuilds. TCC and Keychain ACLs are tied to the
  signature. The ad-hoc branch omits hardened runtime because library validation would reject
  the embedded ad-hoc frameworks.
- [build.sh](../build.sh) signs Sparkle's helpers and the nested Sparkle and llama frameworks
  before the outer bundle. Use `--deep` for verification only. `make dmg` handles Developer ID
  notarization and stapling when `NOTARY_PROFILE` is set. Apple's notarization tool takes a DMG, ZIP
  or package.
- `make develop` installs a build in /Applications for work on this Mac. It terminates the current
  app before replacing and verifying the bundle. Finish any active dictation first. The copy deletes
  files the new build no longer has, because a leftover file invalidates the signature.
- [site/web](../site/web) is the public [website](features/website.md) at
  `https://mikhaben.github.io/viky-voice/`. `make site` builds it with Node 22.23 or newer and pnpm.
  `make site-publish` builds it and pushes the result to the `gh-pages` branch, which GitHub Pages
  serves. It stops when the download link on the page does not work.
- [scripts/release.sh](../scripts/release.sh) drives release preflight, DMG, appcast, GitHub asset
  upload and the feed. Before `make release`, commit the `VERSION` bump and write the release notes
  to `releases/Viky-voice-<version>.html` in the ignored release archive.
  DMGs and deltas are release assets of the public
  [viky-voice-releases](https://github.com/mikhaben/viky-voice-releases) repository. The feed is
  `appcast.xml` on its `main` branch, served by GitHub Pages at the `SUFeedURL` in build.sh. Pages
  can serve the previous feed for up to 10 minutes, so the script waits up to 15 for the new one.
  Sparkle compares `CFBundleVersion`, which [build-number.sh](../scripts/build-number.sh) derives from
  the commit count. Its fixed offset keeps new builds above the ones made before the public history
  started, so never lower it. The untracked releases archive is
  recoverable from the rolling GitHub `updates` release. That release also holds the newest DMG as
  `Viky-voice.dmg`, which is the address the website downloads. Appcast generation rewrites all enclosure
  URLs to that common asset prefix.
- The private half of `SPARKLE_PUBLIC_ED_KEY` in build.sh lives in the maintainer's login Keychain and
  must be backed up outside this Mac: without it, installed apps reject every later update.
  `generate_keys -x <file>` exports it and `generate_keys -f <file>` imports it. Preflight stops when
  the two halves differ.
- A test program that drives Sparkle's installer must be signed by the app's team, or the installer
  drops the connection with error 4005.
- Keep the exact pins in [Package.swift](../Package.swift) deliberate. WhisperKit's release pin
  avoids unstable branch builds. The pre-1.0 MCP SDK and FluidAudio pins avoid API drift.
  Sparkle's pin includes security and dockless update-window fixes. The checksum pins the tested
  binary llama runtime.
