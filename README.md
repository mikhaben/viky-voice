<img src="site/web/src/assets/icon.webp" width="96" alt="">

# Viky Voice

[![Download](https://img.shields.io/badge/macOS-Download-8A7BD8?logo=apple&logoColor=white)](https://github.com/mikhaben/viky-voice-releases/releases/download/updates/Viky-voice.dmg)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Donate-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/justluther)

A small Mac app that types what you say. Press a shortcut, talk, and clean text appears where your
cursor is. It is free, needs no account and can run entirely on your Mac.

[Website](https://mikhaben.github.io/viky-voice/) ·
[Download](https://github.com/mikhaben/viky-voice-releases/releases/download/updates/Viky-voice.dmg) ·
[Report a problem](https://github.com/mikhaben/viky-voice/issues)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/general-dark.webp">
  <img src="docs/images/general-light.webp" width="976" alt="Viky Voice settings open on the General page">
</picture>

## Install

You need a Mac with Apple silicon and macOS 15 or later.

1. Open the downloaded DMG and drag Viky Voice to Applications.
2. Open it. A short tour asks for the microphone and for Accessibility, which lets Viky type into
   other apps. You can skip the tour.
3. Press ⌃⌥Space, talk, and press it again.

Viky lives in the menu bar and checks for updates by itself.

## What it does

- **Dictation.** Tap or hold a shortcut you choose, or let Viky start when you speak. It pastes at the
  cursor and puts your old clipboard back.
- **Speech models.** Parakeet, Whisper and Cohere run on your Mac. With your own key you can use OpenAI,
  Groq, ElevenLabs, Mistral, Fireworks, xAI, OpenRouter or any OpenAI-compatible server.
- **Rewriting.** Turn a take into an email, a list or another language with a local model or a cloud one.
- **Meetings.** Record your microphone and your Mac's sound without a bot in the call. Get a transcript
  with speakers, and a summary if you turn it on.
- **AI agents.** A built-in MCP server lets Claude Code, Codex, Cursor and others take your dictation,
  read your meetings and answer out loud. It listens only on your Mac and requires a token. Each group
  of tools is off until you turn it on.
- **Your words.** Custom vocabulary, snippets, filler-word removal and a searchable history.
- **Looks.** Two themes with four color sets each, in light and dark, and five widget animations.

## Privacy

Viky has no analytics. The first setup uses a speech model on your Mac, so audio stays there. Audio or
text goes to a cloud provider or an agent only after you choose one. API keys are kept in the macOS
Keychain. Recordings, meetings and history are in
`~/Library/Application Support/com.mikeben.vikyvoice/`. **Remove All Data** in General settings moves
them to the Trash and clears your keys and settings.

## Build it yourself

Viky Voice builds on [Viky Engine](https://github.com/mikhaben/viky-engine), which must sit next to it.
You need Xcode with Swift 6.2 or newer, Python 3 and [Rust](https://rustup.rs) with `cargo` on your `PATH`.

```sh
git clone https://github.com/mikhaben/viky-engine.git
git clone https://github.com/mikhaben/viky-voice.git
cd viky-voice
make run
```

| Command | What it does |
| --- | --- |
| `make run` | Builds a debug version and runs it from the terminal |
| `make app` | Builds `build/Viky-voice.app` |
| `make develop` | Builds the app, installs it in `/Applications` and reopens it |
| `make studio` | Opens a preview of the widget in every look |
| `make check` | Runs the tests and all checks. Needs SwiftLint 0.65 and ShellCheck |

To change the code, start with the [feature map](docs/features/README.md) and the
[testing guide](test/TESTING.md). Signing and releases are in
[build and release](docs/build-and-release.md).

## License

Viky Voice is free software under the [GNU General Public License v3.0](LICENSE). Viky Engine is under
the MIT license. Downloaded models and cloud providers have their own terms.
