import Foundation
import Observation
import VikyEngineCore

enum SettingFocus: Hashable {
    case apiKey(String)
    case localModel(String)
    case softwareUpdate
}

enum ErrorFix: Equatable {
    case settings(Pane, focus: SettingFocus?)
    case microphoneAccess
}

enum SettingsPaneRoute {
    static func pane(for error: any Error) -> Pane? {
        switch error {
        case TranscriptionError.missingAPIKey, LLMError.missingAPIKey, MeetingProviderError.missingOpenAIKey:
            .apiKeys
        case ConfigurationError.invalidCustomBaseURL, ConfigurationError.invalidModel,
            ConfigurationError.localModelNotDownloaded, ConfigurationError.localModelDownloading:
            .transcription
        case VoiceConfigurationError.localModelNotDownloaded:
            .voice
        case MeetingProviderError.localModelNotDownloaded, MeetingProviderError.missingLocalModel,
            MeetingProviderError.invalidRoute, MeetingProviderError.unsupportedProvider,
            MeetingProviderError.invalidLanguage:
            .meetingSettings
        case let error as EngineFailureError:
            pane(forEngineFailure: error.failure)
        case let failure as EngineFailure:
            pane(forEngineFailure: failure)
        case HTTPError.server(let code, _) where code == 401 || code == 403:
            .apiKeys
        default:
            nil
        }
    }

    static func pane(forEngineFailure failure: EngineFailure) -> Pane? {
        switch (failure.module, failure.code) {
        case (_, "missing-api-key"), (_, "http-401"), (_, "http-403"): .apiKeys
        case (_, "tts-no-voice"): .voice
        case (.audioInput, "input-device-changed"), (.audioInput, "input-device-lost"),
            (.audioInput, "input-device-unidentified"), (.audioInput, "no-input-device"),
            (.audioInput, EngineFailureMessages.lidClosedCode):
            .recording
        default: nil
        }
    }

    static func fix(for error: any Error, account: String?) -> ErrorFix? {
        switch engineFailure(in: error)?.code {
        case "mic-denied", "mic-permission-timeout": return .microphoneAccess
        default: break
        }
        guard let pane = pane(for: error) else { return nil }
        return .settings(pane, focus: focus(for: error, pane: pane, account: account))
    }

    static func engineFailure(in error: any Error) -> EngineFailure? {
        (error as? EngineFailure) ?? (error as? EngineFailureError)?.failure
    }

    private static func focus(for error: any Error, pane: Pane, account: String?) -> SettingFocus? {
        switch error {
        case _ where pane == .apiKeys:
            (account ?? ProviderKeyAccount.named(in: error)).map(SettingFocus.apiKey)
        case ConfigurationError.localModelNotDownloaded, ConfigurationError.localModelDownloading:
            .localModel(SettingsPreferences.defaults.setting(SettingsKeys.sttModel, default: SettingsDefaults.sttModel))
        case VoiceConfigurationError.localModelNotDownloaded:
            .localModel(SettingsPreferences.defaults.setting(SettingsKeys.ttsModel, default: SettingsDefaults.ttsModel))
        case MeetingProviderError.localModelNotDownloaded:
            .localModel(LocalModelClassification.parakeetModelID)
        case MeetingProviderError.missingLocalModel(let id, _):
            .localModel(id)
        default:
            nil
        }
    }
}

enum ProviderKeyAccount {
    static func named(in error: any Error) -> String? {
        switch error {
        case TranscriptionError.missingAPIKey(let provider), LLMError.missingAPIKey(let provider):
            account(forProvider: provider)
        case MeetingProviderError.missingOpenAIKey:
            KeychainAccounts.openai
        default:
            nil
        }
    }

    static func providerName(for account: String) -> String? {
        STTProviderKind.allCases.first { $0.keychainAccount == account }?.label
            ?? TransformProviderKind.allCases.first { $0.keychainAccount == account }?.label
            ?? TTSProviderKind.allCases.first { $0.keychainAccount == account }?.label
    }

    private static func account(forProvider label: String) -> String? {
        let account =
            STTProviderKind.allCases.first { $0.label == label }?.keychainAccount
            ?? TransformProviderKind.allCases.first { $0.label == label }?.keychainAccount
            ?? TTSProviderKind.allCases.first { $0.label == label }?.keychainAccount
        return account?.isEmpty == false ? account : nil
    }
}

struct ErrorCardCopy: Equatable {
    let title: String
    let detail: String?
    var startsCompact = false

    static func describe(_ error: any Error, phase: FailurePhase?, account: String?) -> ErrorCardCopy {
        let provider = (account ?? ProviderKeyAccount.named(in: error)).flatMap(ProviderKeyAccount.providerName)
        let failure = SettingsPaneRoute.engineFailure(in: error)
        switch error {
        case TranscriptionError.missingAPIKey, LLMError.missingAPIKey, MeetingProviderError.missingOpenAIKey,
            _ where failure?.code == "missing-api-key":
            return ErrorCardCopy(
                title: provider.map { "\($0) needs an API key" } ?? "API key missing",
                detail: provider.map { "Add your \($0) API key to use this provider." }
                    ?? "Add the provider’s API key to continue.",
                startsCompact: true)
        case _ where isUnauthorized(error, failure: failure):
            return ErrorCardCopy(
                title: phase?.failedLabel ?? "API key rejected",
                detail: "\(provider ?? "The provider") rejected the API key. Check the key and try again.",
                startsCompact: true)
        case _ where failure?.code == "mic-denied":
            return ErrorCardCopy(
                title: "Microphone access is off",
                detail: "Allow Viky Voice to use your microphone in System Settings.", startsCompact: true)
        case _ where failure?.code == "mic-permission-timeout":
            return ErrorCardCopy(
                title: EngineFailureMessages.micPermissionTimeoutTitle,
                detail: EngineFailureMessages.micPermissionTimeoutMessage, startsCompact: true)
        case _ where failure?.module == .audioInput && phase == nil:
            return ErrorCardCopy(
                title: "Microphone unavailable", detail: failure.map(EngineFailureMessages.userMessage),
                startsCompact: true)
        case ConfigurationError.localModelNotDownloaded:
            return ErrorCardCopy(title: "Model unavailable", detail: error.localizedDescription)
        case ConfigurationError.localModelDownloading:
            return ErrorCardCopy(title: "Model still downloading", detail: error.localizedDescription)
        case MeetingProviderError.localModelNotDownloaded, MeetingProviderError.missingLocalModel:
            return ErrorCardCopy(title: "Meeting model missing", detail: error.localizedDescription)
        case VoiceConfigurationError.localModelNotDownloaded:
            return ErrorCardCopy(title: "Voice unavailable", detail: error.localizedDescription)
        case is PartialTranscriptionError:
            return ErrorCardCopy(title: "Incomplete transcript", detail: ProviderDiagnostics.summary(of: error))
        default:
            return general(error, phase: phase)
        }
    }

    private static let longestHeadline = 44

    private static func general(_ error: any Error, phase: FailurePhase?) -> ErrorCardCopy {
        let text = ProviderDiagnostics.summary(of: error) ?? error.localizedDescription
        if let phase { return ErrorCardCopy(title: phase.failedLabel, detail: text) }
        if let status = ProviderDiagnostics.status(of: error) {
            let title = "Server error \(status)"
            return ErrorCardCopy(title: title, detail: String(text.dropFirst(title.count + 2)))
        }
        guard text.count > longestHeadline else { return ErrorCardCopy(title: text, detail: nil) }
        return ErrorCardCopy(title: "Viky Voice hit a problem", detail: text)
    }

    private static func isUnauthorized(_ error: any Error, failure: EngineFailure?) -> Bool {
        if case HTTPError.server(401, _) = error { return true }
        return failure?.code == "http-401"
    }
}

enum ProviderDiagnostics {
    private static let appWrittenCodes: Set<String> = [
        "missing-api-key", "stt-audio-too-short", "stt-upload-too-large", "stt-vocabulary-too-large",
        "tts-empty-text", "tts-input-too-long", "tts-no-voice", "tts-unsupported-language",
    ]

    static func status(of error: any Error) -> Int? {
        if case HTTPError.server(let status, _) = error { return status }
        return SettingsPaneRoute.engineFailure(in: error)?.httpStatus
    }

    static func summary(of error: any Error) -> String? {
        switch error {
        case HTTPError.server(let status, let body):
            return "Server error \(status). \(cause(status: status, isQuota: body.contains("insufficient_quota")))"
        case HTTPError.unexpectedBody:
            return unreadableReply
        case LLMError.blocked:
            return "The model declined or cut off this request."
        case is PartialTranscriptionError:
            return "Part of this recording wasn’t transcribed. History shows which part. Retranscribe to try again."
        default:
            return SettingsPaneRoute.engineFailure(in: error).flatMap(summary)
        }
    }

    private static let unreadableReply = "The provider sent a reply Viky Voice couldn’t read. Try again in a moment."

    private static func summary(of failure: EngineFailure) -> String? {
        if let status = failure.httpStatus {
            let cause = cause(status: status, isQuota: failure.retryable == false)
            let seconds = failure.retryAfterSeconds.flatMap { Int(exactly: $0.rounded(.up)) } ?? 0
            let wait = seconds > 0 ? " Try again in \(seconds) s." : ""
            return "Server error \(status). \(cause)\(wait)"
        }
        if let message = EngineFailureMessages.audioInterruptionMessage(for: failure.code) { return message }
        guard failure.module == .stt || failure.module == .tts, !isAppWritten(failure.code) else { return nil }
        switch failure.code {
        case "network":
            return "The connection failed before the provider answered. Check your connection and try again."
        case "stt-timeout", "tts-timeout":
            return "The provider didn’t answer in time. Check your connection and try again."
        case "stt-suspicious-blank": return EngineFailureMessages.userMessage(for: failure)
        case "bad-response": return unreadableReply
        default:
            return failure.module == .stt
                ? "Speech recognition failed (\(failure.code))." : "Speech playback failed (\(failure.code))."
        }
    }

    private static func isAppWritten(_ code: String) -> Bool {
        appWrittenCodes.contains(code) || code.hasPrefix("model-") || code.hasSuffix("-model-missing")
            || code.hasSuffix("-load-failed")
    }

    private static func cause(status: Int, isQuota: Bool) -> String {
        switch status {
        case 400, 422: "The provider couldn’t accept this request. Check the selected model and its settings."
        case 401: "The provider rejected the API key. Check the key and try again."
        case 403: "The provider refused access. Check that the API key can use the selected model."
        case 404: "The provider couldn’t find the model or address. Check the selected model."
        case 408, 504: "The provider didn’t answer in time. Try again in a moment."
        case 413: "The recording is larger than this provider accepts."
        case 415: "The provider doesn’t accept this audio format."
        case 429 where isQuota: "The provider’s quota is used up. Check your plan and billing."
        case 429: "The provider’s rate limit was reached."
        case 498, 500...599: "The provider is having trouble. Try again in a moment."
        default: "The provider refused the request."
        }
    }
}

struct ErrorCardState: Equatable {
    var id = UUID()
    let title: String
    let detail: String?
    let raw: String
    let fix: ErrorFix?
    var isExpanded = true
    let postedAt: ContinuousClock.Instant
    var takeID: UUID?
    var takeGeneration: Int?

    var pane: Pane? {
        if case .settings(let pane, _) = fix { pane } else { nil }
    }

    func isSameFailure(as other: ErrorCardState) -> Bool {
        title == other.title && detail == other.detail && raw == other.raw && fix == other.fix
    }
}

@MainActor
@Observable
final class WidgetCardCenter {
    static let shared = WidgetCardCenter()

    private(set) var errorCard: ErrorCardState?

    func postError(
        _ error: any Error, phase: FailurePhase? = nil, account: String? = nil, headline: String? = nil,
        takeID: UUID? = nil, takeGeneration: Int? = nil, take: TakeTrace? = nil
    ) {
        let resolvedTakeID = take?.id ?? takeID
        let resolvedTakeGeneration = take?.generation ?? takeGeneration
        if let current = errorCard?.takeGeneration, let incoming = resolvedTakeGeneration, incoming < current {
            return
        }
        let account = account?.isEmpty == false ? account : nil
        let copy = ErrorCardCopy.describe(error, phase: phase, account: account)
        let posted = ErrorCardState(
            title: headline ?? copy.title, detail: headline == nil ? copy.detail : copy.detail ?? copy.title,
            raw: copyText(for: error, phase: phase, account: account),
            fix: SettingsPaneRoute.fix(for: error, account: account), isExpanded: !copy.startsCompact,
            postedAt: ContinuousClock.now, takeID: resolvedTakeID, takeGeneration: resolvedTakeGeneration)
        if let errorCard, errorCard.isSameFailure(as: posted) {
            let keepsTrackedOwner = errorCard.takeGeneration != nil && posted.takeGeneration == nil
            if !keepsTrackedOwner, posted.takeID != nil {
                self.errorCard?.takeID = posted.takeID
                self.errorCard?.takeGeneration = posted.takeGeneration
            }
            return
        }
        errorCard = posted
    }

    private func copyText(for error: any Error, phase: FailurePhase?, account: String?) -> String {
        guard let summary = ProviderDiagnostics.summary(of: error) else { return error.localizedDescription }
        let deviceChangeCode = EngineFailureMessages.inputDeviceChangedCode
        let diagnosticCode =
            SettingsPaneRoute.engineFailure(in: error)?.code == deviceChangeCode
            ? deviceChangeCode : nil
        return [
            phase?.failedLabel, account.flatMap(ProviderKeyAccount.providerName).map { "Provider: \($0)" }, summary,
            diagnosticCode.map { "Code: \($0)" },
        ]
        .compactMap(\.self).joined(separator: "\n")
    }

    func setExpanded(_ expanded: Bool, for id: UUID) {
        guard errorCard?.id == id, errorCard?.isExpanded != expanded else { return }
        errorCard?.isExpanded = expanded
    }

    func dismissError(_ id: UUID) {
        guard errorCard?.id == id else { return }
        errorCard = nil
    }

    func clearOnPreflightPass() {
        errorCard = nil
    }

    func delivered(_ take: TakeTrace, latest: Int) {
        guard take.generation == latest else { return }
        if errorCard?.takeID == take.id { return }
        errorCard = nil
    }
}
