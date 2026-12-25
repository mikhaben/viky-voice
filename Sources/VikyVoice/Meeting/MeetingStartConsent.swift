import CryptoKit
import Foundation
import VikyEngineCore

struct MeetingStartConfiguration: Sendable, Equatable {
    let provider: MeetingProviderSnapshot
    let microphone: AudioDeviceSelection
    let processing: MeetingProcessingSnapshot

    var speakerMemory: Bool { processing.speakerMemory == true }

    static func current(speakerMemory: Bool) -> Self {
        Self(provider: MeetingEngineFactory.snapshot(), microphone: .meetingInput(), processing: .current())
            .withSpeakerMemory(speakerMemory)
    }

    func withSpeakerMemory(_ enabled: Bool) -> Self {
        var processing = processing
        processing.speakerMemory = processing.speakerLabels && enabled
        return Self(provider: provider, microphone: microphone, processing: processing)
    }
}

extension AudioDeviceSelection {
    static func meetingInput(defaults: UserDefaults = SettingsPreferences.defaults) -> Self {
        let id = defaults.setting(SettingsKeys.inputDeviceID, default: SettingsDefaults.inputDeviceID)
        let model = defaults.setting(SettingsKeys.inputDeviceModelID, default: SettingsDefaults.inputDeviceModelID)
        return id.isEmpty ? .systemDefault : .device(uid: id, modelID: model.isEmpty ? nil : model)
    }
}

enum MeetingStartConsent {
    static func covers(
        _ configuration: MeetingStartConfiguration, defaults: UserDefaults = SettingsPreferences.defaults
    ) -> Bool {
        guard let digest = digest(of: configuration) else { return false }
        return defaults.object(forKey: SettingsKeys.meetingConfirmedDisclosure) as? String == digest
    }

    static func remember(
        _ configuration: MeetingStartConfiguration, defaults: UserDefaults = SettingsPreferences.defaults
    ) {
        defaults.set(digest(of: configuration), forKey: SettingsKeys.meetingConfirmedDisclosure)
    }

    static func digest(of configuration: MeetingStartConfiguration) -> String? {
        guard let disclosure = Disclosure(configuration) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(disclosure) else { return nil }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(Disclosure.version):\(hash)"
    }

    private struct Disclosure: Encodable {
        static let version = 1

        struct TextRoute: Encodable {
            let provider: String
            let model: String
            let account: String?
        }

        let sources: [MeetingAudioSource]
        let microphone: AudioDeviceSelection
        let route: MeetingProviderKind
        let speechProvider: String?
        let model: String
        let localEngine: String?
        let onDevice: Bool
        let endpoint: String?
        let account: String
        let compressUploads: Bool?
        let labelModel: String?
        let speakerMemory: Bool
        let cleanup: TextRoute?
        let summary: TextRoute?

        init?(_ configuration: MeetingStartConfiguration) {
            let provider = configuration.provider
            let processing = configuration.processing
            if provider.normalProvider == .custom {
                guard let custom = MeetingCustomEndpoint(provider.customBaseURL), !custom.carriesCredentials else {
                    return nil
                }
                endpoint = custom.route
            } else {
                endpoint = nil
            }
            sources = MeetingAudioSource.allCases
            microphone = configuration.microphone
            route = provider.provider
            speechProvider = provider.speechProviderID
            model = provider.model
            localEngine = provider.localEngineID
            onDevice = provider.processesAudioLocally
            account = MeetingEngineFactory.route(for: provider).keychainAccount
            compressUploads = provider.processesAudioLocally ? nil : provider.compressUploads
            labelModel =
                processing.speakerLabels
                ? (provider.provider == .catalog ? provider.model : provider.provider.batchDecodeModel) : nil
            speakerMemory = configuration.speakerMemory
            cleanup = processing.cleanupConfiguration.map {
                TextRoute(
                    provider: $0.provider.rawValue, model: $0.model, account: $0.provider.keychainAccount)
            }
            summary = processing.summaryModelID.map {
                TextRoute(
                    provider: processing.summaryProviderID ?? TransformProviderKind.local.rawValue, model: $0,
                    account: processing.summaryRoute?.keychainAccount)
            }
        }
    }
}

struct MeetingCustomEndpoint {
    let origin: String
    let route: String
    let carriesCredentials: Bool

    init?(_ raw: String?) {
        guard let raw, let url = try? STTEngineFactory.customEndpoint(raw),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(), let host = components.encodedHost?.lowercased(),
            !host.isEmpty
        else { return nil }
        origin = "\(scheme)://\(host)\(components.port.map { ":\($0)" } ?? "")"
        route = origin + components.percentEncodedPath
        carriesCredentials =
            components.user != nil || components.password != nil || components.query != nil
            || components.fragment != nil
    }
}

struct MeetingStartNotice: Equatable {
    static let title = "Record this meeting?"
    static let consent = "Get everyone’s consent before recording."

    let paragraphs: [String]
}

extension MeetingEntry {
    func retryConfirmationMessage(onDeviceProvider: MeetingProviderSnapshot?) -> String {
        var disclosures: [String]
        if provider.processesAudioLocally {
            disclosures = ["Retrying with \(provider.modelLabel) transcribes all retained audio on this Mac."]
        } else {
            disclosures = [
                "Retrying sends all retained audio to \(provider.disclosedTranscriptionDestination) and may incur charges."
            ]
        }
        let processing = effectiveProcessing
        if let cleanup = processing.cleanupConfiguration, cleanup.provider != .local {
            disclosures.append(
                "Transcript text may be sent to \(cleanup.provider.label) (\(cleanup.model)) for cleanup.")
        }
        if let summary = processing.summaryRoute, summary.provider != .local {
            disclosures.append(
                "Transcript text may be sent to \(summary.provider.label) (\(summary.model)) for a summary.")
        }
        if let onDeviceProvider {
            disclosures.append("Transcribing with \(onDeviceProvider.modelLabel) keeps audio and text on this Mac.")
        }
        disclosures.append("Your saved transcript stays available until the retry succeeds.")
        return disclosures.joined(separator: " ")
    }
}

extension MeetingProviderSnapshot {
    fileprivate var disclosedTranscriptionDestination: String {
        guard normalProvider == .custom else { return providerLabel }
        let origin = MeetingCustomEndpoint(customBaseURL)?.origin ?? "an unsupported endpoint"
        return "\(providerLabel) at \(origin)"
    }
}

extension MeetingStartConfiguration {
    var notice: MeetingStartNotice {
        var paragraphs = [
            "Viky records your microphone and all Mac system audio except Viky Voice, including sounds outside the call.",
            transcriptionDisclosure,
        ]
        let text = [cleanupDisclosure, summaryDisclosure].compactMap { $0 }
        if !text.isEmpty { paragraphs.append(text.joined(separator: " ")) }
        var retention =
            "The recording and transcript stay on this Mac until you delete the meeting, including audio kept for recovery if processing is interrupted."
        if speakerMemory {
            retention += " Voiceprints of other speakers also stay on this Mac, so Viky can recognize them next time."
        }
        paragraphs.append(retention)
        return MeetingStartNotice(paragraphs: paragraphs)
    }

    var consentMessage: String {
        (notice.paragraphs + [MeetingStartNotice.consent]).joined(separator: "\n\n")
    }

    private var transcriptionDisclosure: String {
        let model = provider.modelLabel
        if provider.processesAudioLocally {
            return provider.requiresArchive
                ? "Viky transcribes on this Mac with \(model) after Stop. There is no live transcript."
                : "Viky transcribes on this Mac with \(model) during the meeting."
        }
        if provider.provider == .openAIRealtime {
            let live = "Viky sends live audio to OpenAI for transcription with \(model)."
            guard processing.speakerLabels else { return live }
            return live
                + " Each speaker turn is also sent to OpenAI with \(provider.provider.batchDecodeModel) for labels during and after the meeting."
        }
        let upload =
            "Viky sends audio to \(provider.disclosedTranscriptionDestination) for transcription with \(model) after Stop, not during recording."
        guard processing.speakerLabels else { return upload }
        return upload + " Speaker turns may also be sent there for labels."
    }

    private var cleanupDisclosure: String? {
        guard let cleanup = processing.cleanupConfiguration else { return nil }
        guard cleanup.provider == .local else {
            return
                "Transcript text is sent to \(cleanup.provider.label) (\(cleanup.model)) for cleanup after the meeting."
        }
        return "Transcript cleanup is processed on this Mac with \(localModelName(cleanup.model))."
    }

    private var summaryDisclosure: String? {
        guard let model = processing.summaryModelID else { return nil }
        guard let route = processing.summaryRoute else {
            return "The saved summary provider is unsupported, so no summary is made."
        }
        guard route.provider == .local else {
            return
                "Transcript text, not audio, is sent to \(route.provider.label) (\(model)) for a summary after the meeting."
        }
        return "The summary is made on this Mac with \(localModelName(model))."
    }

    private func localModelName(_ id: String) -> String {
        LocalTextModelCatalog.model(id: id)?.displayName ?? id
    }
}
