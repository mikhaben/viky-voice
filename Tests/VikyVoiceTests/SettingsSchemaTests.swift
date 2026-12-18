import Foundation
import Testing

@testable import VikyVoice

@Suite("Persisted settings schema")
struct SettingsSchemaTests {
    @Test("launch cleanup drops the retired licensing data and keeps live settings")
    func retiredLicensingDefaultsAreRemoved() throws {
        let suite = "SettingsSchemaTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Date(), forKey: "licenseTrialStart")
        defaults.set("VIKY-3F8A-1B2C-9D0E-4T9K", forKey: "licenseKey")
        defaults.set("lapsed", forKey: "licenseDebugPhase")
        defaults.set(true, forKey: SettingsKeys.copyToClipboard)

        RetiredDefaults.remove(from: defaults)

        #expect(defaults.object(forKey: "licenseTrialStart") == nil)
        #expect(defaults.object(forKey: "licenseKey") == nil)
        #expect(defaults.object(forKey: "licenseDebugPhase") == nil)
        #expect(defaults.bool(forKey: SettingsKeys.copyToClipboard))
    }

    @Test("STT provider raw values stay stable")
    func sttProviderRawValues() {
        #expect(
            STTProviderKind.allCases.map(\.rawValue)
                == ["groq", "openai", "elevenLabs", "mistral", "fireworks", "xai", "openRouter", "custom", "local"])
    }

    @Test("TTS provider raw values stay stable")
    func ttsProviderRawValues() {
        #expect(
            TTSProviderKind.allCases.map(\.rawValue)
                == ["system", "openai", "elevenLabs", "google", "xai", "openRouter", "local"])
    }

    @Test("language hint raw values stay stable")
    func languageHintRawValues() {
        #expect(
            LanguageHint.allCases.map(\.rawValue)
                == [
                    "auto", "en", "es", "fr", "de", "it", "pt", "nl", "pl", "sv", "uk", "ru", "tr", "ar", "hi", "zh",
                    "ja", "ko",
                ])
    }

    @Test("hotkey mode raw values stay stable")
    func hotkeyModeRawValues() {
        #expect(HotkeyMode.allCases.map(\.rawValue) == ["hold", "toggle", "voiceActivated"])
    }

    @Test("meeting provider defaults to local Parakeet without touching dictation settings")
    func meetingProviderDefault() {
        #expect(SettingsDefaults.meetingProvider == .localParakeet)
        #expect(SettingsKeys.meetingProvider == "meetingProvider")
    }

    @Test(
        "persisted meeting routes decode to their original provider kinds",
        arguments: [
            ("localParakeet", MeetingProviderKind.localParakeet),
            ("openAIRealtime", MeetingProviderKind.openAIRealtime),
            ("catalog", MeetingProviderKind.catalog),
        ])
    func meetingProviderRawValues(rawValue: String, kind: MeetingProviderKind) {
        #expect(MeetingProviderKind(rawValue: rawValue) == kind)
        #expect(kind.rawValue == rawValue)
    }

    @Test("the live transcript window opens by default")
    func meetingLiveWindowDefault() {
        #expect(SettingsKeys.meetingLiveWindow == "meetingLiveWindow")
        #expect(SettingsDefaults.meetingLiveWindow)
    }

    @Test("meeting enhancement states keep their persisted raw values")
    func meetingEnhancementRawValues() {
        #expect(MeetingEnhancementState.pending.rawValue == "pending")
        #expect(MeetingEnhancementState.done.rawValue == "done")
        #expect(MeetingEnhancementState.unsupported.rawValue == "unsupported")
        #expect(MeetingEnhancementState.failed.rawValue == "failed")
        #expect(MeetingEnhancementState.awaitingModels.rawValue == "awaitingModels")
    }

    @Test("transform provider raw values stay stable")
    func transformProviderRawValues() {
        #expect(
            TransformProviderKind.allCases.map(\.rawValue)
                == ["groq", "openai", "anthropic", "google", "openRouter", "mistral", "local"])
    }
}

@Suite("Delivery defaults")
struct DeliveryDefaultsTests {
    /// The defaults must be a fixed point of the mode mapping: resolve them to a mode, write that
    /// mode's canonical triple back, and nothing moves. They weren't — `copyToClipboard = true`
    /// with `restoreClipboard = true` resolved to `.pasteKeep`, whose storage turns the restore
    /// flag off, so a fresh install never restored the clipboard it advertised restoring.
    @MainActor
    @Test("the shipped delivery triple round-trips through DeliveryMode unchanged")
    func defaultsAreAFixedPoint() {
        let mode = DeliveryMode.resolve(
            copy: SettingsDefaults.copyToClipboard,
            paste: SettingsDefaults.pasteAtCursor,
            restore: SettingsDefaults.restoreClipboard)
        let storage = mode.storage

        #expect(mode == .pasteRestore)
        #expect(storage.copy == SettingsDefaults.copyToClipboard)
        #expect(storage.paste == SettingsDefaults.pasteAtCursor)
        #expect(storage.restore == SettingsDefaults.restoreClipboard)
    }

    /// `Paster`'s own gate — the one the default triple used to fail.
    @MainActor
    @Test("the shipped defaults actually reach the clipboard-restore path")
    func defaultsReachTheRestorePath() {
        #expect(SettingsDefaults.restoreClipboard && !SettingsDefaults.copyToClipboard)
    }
}
