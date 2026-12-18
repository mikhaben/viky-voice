import SwiftUI

struct APIKeysSettingsView: View {
    @State private var groqKey = Keychain.get(account: STTProviderKind.groq.keychainAccount)
    @State private var openAIKey = Keychain.get(account: STTProviderKind.openai.keychainAccount)
    @State private var elevenLabsKey = Keychain.get(account: STTProviderKind.elevenLabs.keychainAccount)
    @State private var mistralKey = Keychain.get(account: STTProviderKind.mistral.keychainAccount)
    @State private var fireworksKey = Keychain.get(account: STTProviderKind.fireworks.keychainAccount)
    @State private var xaiKey = Keychain.get(account: STTProviderKind.xai.keychainAccount)
    @State private var anthropicKey = Keychain.get(account: KeychainAccounts.anthropic)
    @State private var googleKey = Keychain.get(account: KeychainAccounts.google)
    @State private var openRouterKey = Keychain.get(account: KeychainAccounts.openRouter)
    @State private var customKey = Keychain.get(account: STTProviderKind.custom.keychainAccount)

    var body: some View {
        SettingsPane {
            SettingsGroup("API Keys") {
                APIKeyRow(
                    "Groq", voice: true, transform: true, text: $groqKey, account: STTProviderKind.groq.keychainAccount)
                GlassDivider()
                APIKeyRow(
                    "OpenAI", voice: true, transform: true, speech: true, text: $openAIKey,
                    account: STTProviderKind.openai.keychainAccount)
                GlassDivider()
                APIKeyRow(
                    "ElevenLabs", voice: true, transform: false, speech: true, text: $elevenLabsKey,
                    account: STTProviderKind.elevenLabs.keychainAccount)
                GlassDivider()
                APIKeyRow(
                    "Mistral", voice: true, transform: true, text: $mistralKey,
                    account: STTProviderKind.mistral.keychainAccount)
                GlassDivider()
                APIKeyRow(
                    "Fireworks", voice: true, transform: false, text: $fireworksKey,
                    account: STTProviderKind.fireworks.keychainAccount)
                GlassDivider()
                APIKeyRow(
                    "xAI", voice: true, transform: false, speech: true, text: $xaiKey,
                    account: STTProviderKind.xai.keychainAccount)
                GlassDivider()
                APIKeyRow(
                    "Anthropic", voice: false, transform: true, text: $anthropicKey,
                    account: KeychainAccounts.anthropic)
                GlassDivider()
                APIKeyRow(
                    "Google", voice: false, transform: true, speech: true, text: $googleKey,
                    account: KeychainAccounts.google)
                GlassDivider()
                APIKeyRow(
                    "OpenRouter", voice: true, transform: true, speech: true, text: $openRouterKey,
                    account: KeychainAccounts.openRouter)
                GlassDivider()
                APIKeyRow(
                    "Custom", voice: true, transform: false, text: $customKey,
                    account: STTProviderKind.custom.keychainAccount)
            }
        }
    }
}

/// A key's capability badges: which pipelines it unlocks. Mirrors whichever of
/// `STTProviderKind`/`TransformProviderKind`/`TTSProviderKind` share that provider's Keychain
/// account — e.g. Groq's key unlocks both voice (STT) and wand (transformations); Google's
/// unlocks wand (transformations) and speech (TTS), never voice (STT).
private struct APIKeyCapabilityBadges: View {
    var voice: Bool
    var transform: Bool
    var speech: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if voice { badge("mic.fill", help: "Speech to text") }
            if transform { badge("wand.and.stars", help: "Text transformations") }
            if speech { badge("person.wave.2.fill", help: "Text to speech") }
        }
    }

    private func badge(_ systemName: String, help: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Color.csLabel)
            .frame(width: 16, height: 16)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.csWell))
            .help(help)
    }
}

/// One API-key row: label, capability badges, and the secure field. Tracks its own Keychain
/// write result — `Keychain.set` restores the previous value on failure (e.g. a locked
/// keychain), so the row surfaces that instead of leaving the field looking saved when it isn't.
private struct APIKeyRow: View {
    let label: String
    var voice: Bool
    var transform: Bool
    var speech: Bool = false
    @Binding var text: String
    let account: String
    @State private var saveFailed = false
    /// The value as of the last successful commit; the field is dirty until it differs.
    @State private var savedValue = ""
    @State private var dirty = false

    init(_ label: String, voice: Bool, transform: Bool, speech: Bool = false, text: Binding<String>, account: String) {
        self.label = label
        self.voice = voice
        self.transform = transform
        self.speech = speech
        self._text = text
        self.account = account
        _savedValue = State(initialValue: text.wrappedValue)
    }

    // Built directly rather than via `SettingsRow` so the capability badges can sit next to the
    // provider name (a plain-`String` label can't carry them); layout mirrors `SettingsRow`.
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.csTitle)
                    APIKeyCapabilityBadges(voice: voice, transform: transform, speech: speech)
                }
                if saveFailed {
                    AlertHint(text: "Not saved — Keychain write failed")
                }
            }
            Spacer(minLength: 8)
            GlassTextField(
                placeholder: "API key", text: $text, isSecure: true, clearable: true,
                onFocusChange: { focused in
                    // Commit once on focus loss (and on Return below): a per-keystroke SecItem write
                    // hammers securityd with ~50 IPC round-trips for one pasted key.
                    if !focused { commitKey() }
                },
                onCommit: {
                    // The clear button changes the binding without changing focus, so mark it dirty
                    // before committing the blank value.
                    dirty = true
                    commitKey()
                }
            )
            .onSubmit { commitKey() }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .settingFocus(.apiKey(account))
        .onAppear { savedValue = text }
        .onChange(of: text) { _, newValue in
            saveFailed = false
            dirty = newValue != savedValue
        }
    }

    /// Writes the field's value to the Keychain when it differs from what's stored.
    private func commitKey() {
        guard dirty else { return }
        dirty = false
        savedValue = text
        saveFailed = !Keychain.set(text, account: account)
    }
}
