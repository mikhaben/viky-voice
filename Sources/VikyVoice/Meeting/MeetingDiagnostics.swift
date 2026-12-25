import Foundation
import VikyEngineCore

extension MeetingSourceState {
    var lostCapture: Bool {
        guard case .failed(let failure) = self else { return false }
        return failure.module != .stt
    }
}

enum MeetingStatusText: String, CaseIterable {
    case unidentified = "Viky ran into a problem it couldn’t identify."
    case cancelled = "Meeting cancelled."
    case cancelledKeepingAudio = "Meeting cancelled. Its recovery audio was kept."
    case cleanupIncomplete = "Transcript cleanup did not accept every chunk. Retry cleanup to try again."
    case cleanupNoResult = "Transcript cleanup produced no result."
    case cleanupPassTimedOut = "Transcript cleanup exceeded its deadline."
    case cleanupRequestTimedOut = "Transcript cleanup exceeded its request deadline."
    case labelsAwaitModels = "Some speech has no retained audio; available audio is waiting for speaker models."
    case labelsIncomplete =
        "Speaker labels are incomplete or unavailable; recording does not have complete retained audio and attribution."
    case labelsIncompleteAttribution =
        "Speaker labels are incomplete: some transcript speech has no retained audio or attribution."
    case labelsIncompleteNoAudio = "Speaker labels are incomplete: this recording kept no usable audio."
    case labelsNoAudio = "This recording kept no audio, so speaker labels could not be produced."
    case labelsNotCovered = "Speaker labels are unavailable: no usable retained audio covers the transcript speech."
    case labelsUnsupported = "Speaker labels are not available for this meeting provider."
    case labelsWaitForTranscript =
        "Speaker labels are incomplete while primary transcription is unfinished. Any retained audio is kept for Retry."
    case labelsLostAudio = "Speaker enhancement could not resume because its recovery audio is gone."
    case replayBoundaryOverlap =
        "The replacement overlaps transcript text beyond the archived audio. The original transcript was kept."
    case replayIncomplete =
        "Replay processed retained audio only; some earlier transcript speech has no complete retained source."
    case replayUnverified = "The archived audio coverage could not be verified. The original transcript was kept."
    case replayCancelled = "The retry was cancelled. Your saved meeting was kept."
    case replayDidNotFinish = "The retry didn’t finish. Your saved meeting was kept."
    case retryModelChanged = "The meeting or model changed. Reopen the meeting and choose a model again."
    case recoveryAudioNotRemoved = "Viky couldn’t remove this meeting’s recovery audio."
    case archiveFailed = "The audio archive couldn’t be saved."
    case deferredFailed = "Viky couldn’t transcribe the audio archive."
    case fileFailed = "Viky couldn’t save this meeting’s files. Check free disk space."
    case audioTooShort = "The audio was too short to transcribe."
    case keyMissing = "The provider needs an API key. Add it in Settings → API Keys."
    case meetingModelMissing = "Download the selected meeting model in Settings → Meetings."
    case modelMissing = "The speech model is missing. Download it in Settings → Meetings."
    case modelFailed = "The speech model couldn’t start. Try again in a moment."
    case outputLimit = "The model reached its output limit before finishing."
    case routeInvalid =
        "The saved meeting speech route is invalid. Choose its provider and model in Settings → Meetings."
    case speechFailed = "Speech recognition failed."
    case speechTimedOut = "Speech recognition didn’t finish in time."
    case summaryProviderUnsupported =
        "The saved summary provider is unsupported. Choose another in Settings → Meetings."
}

enum MeetingDiagnostics {
    static func text(for error: any Error) -> String {
        if let failure = SettingsPaneRoute.engineFailure(in: error) { return text(forFailure: failure, source: nil) }
        switch error {
        case MeetingProviderError.missingLocalModel: return MeetingStatusText.meetingModelMissing.rawValue
        case MeetingProviderError.invalidRoute, MeetingProviderError.unsupportedProvider:
            return MeetingStatusText.routeInvalid.rawValue
        case LLMError.outputTruncated: return MeetingStatusText.outputLimit.rawValue
        case is URLError: return connectionFailed
        default: break
        }
        if let summary = ProviderDiagnostics.summary(of: error) { return summary }
        if let text = recognized(error.localizedDescription) { return text }
        let isFile = [NSCocoaErrorDomain, NSPOSIXErrorDomain].contains((error as NSError).domain)
        return (isFile ? MeetingStatusText.fileFailed : .unidentified).rawValue
    }

    static func text(forFailure failure: EngineFailure, source: MeetingAudioSource?) -> String {
        if failure.httpStatus != nil || transportCodes.contains(failure.code) {
            var lasting = failure
            lasting.retryAfterSeconds = nil
            return ProviderDiagnostics.summary(of: lasting) ?? MeetingStatusText.speechFailed.rawValue
        }
        if silenceCodes.contains(failure.code), let source { return silent(source) }
        if isCaptureLoss(failure) { return captureIncomplete(source, code: failure.code) }
        return statusText(for: failure).rawValue
    }

    static func texts(in saved: String?...) -> [String] {
        var seen: Set<String> = []
        return saved.compactMap { $0 }.flatMap { texts(inMessage: $0) }.filter { seen.insert($0).inserted }
    }

    static func lostCapture(_ source: MeetingAudioSource, in saved: String?) -> Bool {
        texts(in: saved).contains(captureIncomplete(source))
    }

    static func isCaptureLoss(_ failure: EngineFailure) -> Bool {
        failure.code == "meeting-microphone-start-failed"
            || failure.module == .audioInput && !archiveCodes.contains(failure.code)
    }

    static func audioNotKept(freeGB: String) -> String {
        "Audio was not kept because only \(freeGB) GB was free. Viky needs 2 GB."
    }

    static func cleanupRejected(chunk: Int) -> String { "Cleanup rejected an invalid response for chunk \(chunk)." }

    static func playbackUnavailable(for sources: [MeetingAudioSource]) -> String {
        let labels = sources.map { $0 == .system ? "Mac audio" : "microphone" }
        return "Playback audio could not be prepared for \(labels.joined(separator: ", "))."
    }

    private static let archiveCodes: Set<String> = [
        "meeting-audio-out-of-order", "meeting-audio-write-failed", "meeting-audio-validation-failed",
        "meeting-archive-invalid-format", "meeting-deferred-archive-stopped", "meeting-deferred-empty-archive",
        "meeting-deferred-requires-archive",
    ]
    private static let silenceCodes: Set<String> = ["meeting-source-silent", "meeting-source-no-audio-frames"]

    static func isSilence(_ failure: EngineFailure) -> Bool { silenceCodes.contains(failure.code) }
    private static let transportCodes: Set<String> = ["network", "stt-timeout", "bad-response"]

    private static let connectionFailed = text(
        forFailure: EngineFailure(module: .stt, kind: .recoverable, code: "network", message: ""), source: nil)

    private static func statusText(for failure: EngineFailure) -> MeetingStatusText {
        let code = failure.code
        if archiveCodes.contains(code) { return .archiveFailed }
        if code == "meeting-deferred-failed" { return .deferredFailed }
        if code.hasSuffix("-deadline") { return .speechTimedOut }
        guard failure.module == .stt else { return .unidentified }
        if code == "missing-api-key" { return .keyMissing }
        if code == "stt-audio-too-short" { return .audioTooShort }
        if code.hasSuffix("-missing") { return .modelMissing }
        if code.hasPrefix("model-") || code.hasSuffix("-load-failed") || code.hasSuffix("-warmup-failed") {
            return .modelFailed
        }
        return .speechFailed
    }

    private static func captureIncomplete(_ source: MeetingAudioSource?, code: String? = nil) -> String {
        switch (code, source) {
        case ("mic-denied", _): EngineFailureMessages.micDeniedMessage
        case ("mic-permission-timeout", _): EngineFailureMessages.micPermissionTimeoutMessage
        case ("meeting-process-object-unavailable", _): EngineFailureMessages.meetingProcessUnavailableMessage
        case ("no-input-device", _): EngineFailureMessages.noInputDeviceMessage
        case (EngineFailureMessages.lidClosedCode, _): EngineFailureMessages.lidClosedMessage
        case (_, .system): "Viky couldn’t record all of the Mac audio."
        case (_, .microphone): "Viky couldn’t record all of the microphone audio."
        case (_, nil): "Viky couldn’t record the meeting audio."
        }
    }

    private static func silent(_ source: MeetingAudioSource) -> String {
        source == .system ? "No sound arrived from Mac audio." : "No sound arrived from the microphone."
    }

    private static func texts(inMessage message: String) -> [String] {
        if let whole = recognized(message) { return [whole] }
        let parts = message.components(separatedBy: "; ").filter { $0.contains { $0.isLetter || $0.isNumber } }
        guard !parts.isEmpty else { return [] }
        let known = parts.compactMap { recognized($0) ?? savedStatus($0) }
        return known.isEmpty ? [MeetingStatusText.unidentified.rawValue] : known
    }

    private static func recognized(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let current = earlierTexts[text] { return current }
        return appWritten.contains(withoutNumbers(text)) ? text : nil
    }

    private static func savedStatus(_ text: String) -> String? {
        guard let match = text.prefixMatch(of: /Server error ([0-9]{3})\b/), let status = Int(match.1) else {
            return nil
        }
        let quota = ProviderDiagnostics.summary(of: HTTPError.server(status, "insufficient_quota"))
        return text == quota ? quota : ProviderDiagnostics.summary(of: HTTPError.server(status, ""))
    }

    private static func withoutNumbers(_ text: String) -> String { text.replacing(/[0-9]+/, with: "#") }

    private static let earlierTexts = [
        "system audio capture stream ended before intentional stop": captureIncomplete(.system),
        "microphone capture stream ended before intentional stop": captureIncomplete(.microphone),
    ]

    private static let appWritten = Set(
        (MeetingStatusText.allCases.map(\.rawValue) + captureTexts + providerTexts + errorTexts).map(withoutNumbers))

    private static var captureTexts: [String] {
        let sources: [MeetingAudioSource] = [.system, .microphone]
        var texts = [
            captureIncomplete(nil), EngineFailureMessages.micDeniedMessage, EngineFailureMessages.noInputDeviceMessage,
            EngineFailureMessages.lidClosedMessage,
            EngineFailureMessages.micPermissionTimeoutMessage, EngineFailureMessages.meetingProcessUnavailableMessage,
            audioNotKept(freeGB: "0.0"), cleanupRejected(chunk: 0), playbackUnavailable(for: sources),
            playbackUnavailable(for: sources.reversed()),
        ]
        for source in sources {
            texts += [captureIncomplete(source), silent(source), playbackUnavailable(for: [source])]
        }
        return texts
    }

    private static var providerTexts: [String] {
        let labels = STTProviderKind.allCases.map(\.label) + TransformProviderKind.allCases.map(\.label)
        let transport = transportCodes.map { code in
            text(
                forFailure: EngineFailure(module: .stt, kind: .recoverable, code: code, message: ""), source: nil)
        }
        let refusals = [
            ProviderDiagnostics.summary(of: LLMError.blocked("")),
            ProviderDiagnostics.summary(of: HTTPError.unexpectedBody(endpoint: "", body: "")),
        ]
        return labels.map { missingAPIKeyMessage(provider: $0) } + transport + refusals.compactMap { $0 }
    }

    private static var errorTexts: [String] {
        var errors: [any Error] = [
            MeetingCaptureLeaseError.alreadyHeld, MeetingCaptureLeaseError.dictationActive,
            MeetingProviderError.localModelNotDownloaded, MeetingProviderError.archiveRequired,
            MeetingProviderError.invalidLanguage, MeetingStoreError.deleted, MeetingSummaryError.emptyTranscript,
            MeetingSummaryError.emptySummary, ConfigurationError.invalidCustomBaseURL,
            ConfigurationError.invalidModel, ConfigurationError.localModelNotDownloaded,
            HTTPError.invalidResponse, HTTPError.timedOut, LLMError.invalidResponse,
            LocalTextError.promptTooLong(promptTokens: 0, outputTokens: 0, contextLimit: 0),
            LocalTextError.outputLimit(tokens: 0), LocalTextError.invalidText,
            LocalTextError.deadlineExceeded(seconds: 0), LocalTextError.quitting,
        ]
        for name in LocalTextModelCatalog.models.map(\.displayName) {
            errors += [LocalTextError.notInstalled(name), LocalTextError.loadFailed(name)]
            errors.append(LocalTextError.beingRemoved(name))
        }
        return errors.map { $0.localizedDescription }
    }
}
