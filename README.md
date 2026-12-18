# Viky Voice

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

A native macOS menu-bar dictation app. Press a hotkey → speak → the transcript (optionally
rewritten by an LLM) lands wherever your cursor is. Menu-bar only, no Dock icon, macOS 15+,
single-target Swift package.

## Features

- **Trigger your way** — hold-to-talk, toggle, or voice-activated mode; default hotkey
  ⌃⌥Space (cancel with ⌃⌥⎋), rebindable to almost any key.
- **Cloud or on-device transcription** — Groq, OpenAI, Mistral, ElevenLabs, Fireworks, xAI,
  OpenRouter, any custom OpenAI-compatible endpoint, or local WhisperKit, Parakeet, and Cohere models (curated list,
  plus paste any Hugging Face link to download a model).
- **Meetings** — shared speech catalog and local downloads, live Parakeet/Realtime or archive-backed
  transcription after Stop; separately opted-in cleanup and local/cloud experimental summaries.
- **Transformations** — optional LLM rewrite presets (translate, polish, summarize…) via
  Groq, OpenAI, Anthropic, Google, Mistral, or OpenRouter, with a built-in test runner.
- **Careful delivery** — pastes at the cursor via synthetic ⌘V and restores your previous
  clipboard afterward; clipboard managers are told to skip the transient write.
- **Recordings history** — playback with progress/restart/stop, search, retention limits
  (never/300/100/25), custom save folder, per-take error reporting.
- **Floating status widget** — click to start, pause or resume a recording. Right-click to
  stop and transcribe, cancel, or pause Viky. With "Show over full screen apps" off, it hides on
  displays showing a full-screen app or a borderless full-screen game.
- **Accuracy helpers** — custom vocabulary and context prompt, language hint (auto plus RU, UK,
  EN, ES, FR, DE, IT, PT), filler-word removal, silence gate against Whisper's "Thank you."
  hallucinations.
- **MCP server** — a local, loopback-only server (on by default; Settings → MCP turns it off)
  exposes your recordings, transformations, and settings as agent tools over HTTP, with bearer
  auth on by default, an approval gate for non-read tools, and spoken replies through the
  engine's text-to-speech adapters (OpenAI, ElevenLabs, Google, xAI, OpenRouter, on-device, or
  the built-in system voice).
- **No analytics.** Nothing is collected, ever. API keys live in the Keychain.

## Build & run

Use a Swift 6.2 or newer toolchain on macOS. Clone [Viky Engine](https://github.com/mikhaben/viky-engine)
next to this checkout, so the two folders are siblings:

```sh
git clone https://github.com/mikhaben/viky-engine.git
git clone https://github.com/mikhaben/viky-voice.git
cd viky-voice
```

```sh
make run     # debug build, runs in the foreground from the terminal
make app     # release build.sh pipeline: assembles Viky-voice.app, codesigns
make studio  # build and check Viky Widget Studio with the same Metal renderers
make check   # tests, lint and static configuration
```

Open `build/Viky Widget Studio.app` to try the five styles with sample audio or microphone levels.
See [build, signing and release](docs/build-and-release.md) for signing identities and DMG notarization.

## First run

Two permission prompts happen on first use, both lazily — not at launch:

- **Microphone** — on first hotkey press.
- **Paste (Accessibility)** — on first delivery with "paste at cursor" enabled; the
  General settings pane shows both grants and deep-links to the right pane.

## Data

`~/Library/Application Support/com.mikeben.vikyvoice/`
- `Recordings/<uuid>.m4a` — recorded takes
- `recordings.json` — recording history (transcript, transformed text, provider, errors)
- `transformations.json` — LLM transformation presets

API keys live in the Keychain, not in these files.

## Non-goals (v1)

No analytics, no transformation chains, no Mac App Store
distribution (synthetic ⌘V is a Guideline 2.4.5 rejection — this ships direct/Developer ID),
no Fn/Globe-key hotkey.

## License

Viky Voice is free software under the [GNU General Public License v3.0](LICENSE). Viky Engine,
which it builds on, is MIT-licensed. Downloaded models and provider services carry their own terms.
