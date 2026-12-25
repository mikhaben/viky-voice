import Foundation
import Testing
import VikyEngineAppleAudio
import VikyEngineCore

@testable import VikyVoice

private let noVoiceFailure = EngineFailure(
    module: .tts, kind: .recoverable, code: "tts-no-voice", message: "No voice selected.")
private let missingTTSKeyFailure = EngineFailure(
    module: .tts, kind: .recoverable, code: "missing-api-key", message: "Missing API key.")

@MainActor
@Suite("Widget errors")
struct WidgetErrorTests {
    @Test("notifications keep provider replies out of their titles and bodies")
    func notificationPrivacy() {
        let failure = EngineFailure(
            module: .tts, kind: .recoverable, code: "tts-stream-broke", message: "private reply")
        let speech = Notifier.failureContent(EngineFailureMessages.error(for: failure))
        #expect(!speech.title.contains("private reply"))
        #expect(speech.body == "Speech playback failed (tts-stream-broke).")
        let response = HTTPError.server(500, "private reply")
        let server = Notifier.failureContent(response, phase: .transformation)
        #expect(server.title == FailurePhase.transformation.failedLabel)
        #expect(server.body == ProviderDiagnostics.summary(of: response))
        #expect(!server.body.contains("private reply"))
        #expect(Notifier.failureContent(noVoiceFailure).body == noVoiceFailure.localizedDescription)
    }

    @Test("a changed microphone shows recovery steps and copies a safe diagnostic", arguments: [false, true])
    func changedMicrophoneUsesAppCopy(wrapped: Bool) throws {
        let failure = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "input-device-changed",
            message: "capture was authorized for device SyntheticBuiltInMic, but the graph bound SyntheticAggregate-1",
            underlying: "SyntheticBuiltInMic -> SyntheticAggregate-1")
        let appError = EngineFailureMessages.error(for: failure)
        let error: any Error = wrapped ? appError : failure
        let message = "The microphone changed. Check Microphone in Recording settings and try again."

        #expect(appError.localizedDescription == message)
        #expect(appError.failure == failure)
        #expect(ErrorPresenter.transcriptionMessage(for: error) == message)

        let center = WidgetCardCenter()
        center.postError(error)
        let card = try #require(center.errorCard)
        #expect(card.title == "Microphone unavailable")
        #expect(card.detail == message)
        #expect(!card.isExpanded)
        #expect(card.raw == "\(message)\nCode: input-device-changed")

        let notification = Notifier.failureContent(error)
        #expect(notification.title == "Viky Voice")
        #expect(notification.body == message)
        let phased = Notifier.failureContent(error, phase: .transcription)
        #expect(phased.title == "Transcription failed")
        #expect(phased.body == message)
    }

    @Test("an unmapped microphone failure keeps its fallback wording")
    func unmappedMicrophoneFailureKeepsFallback() throws {
        let failure = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "input-graph-unavailable",
            message: "The audio graph could not start.")
        let error = EngineFailureMessages.error(for: failure)
        let center = WidgetCardCenter()
        center.postError(error)
        let card = try #require(center.errorCard)
        #expect(card.detail == failure.message)
        #expect(card.raw == failure.message)
        let notification = Notifier.failureContent(error)
        #expect(notification.title == failure.message)
        #expect(notification.body == failure.message)
    }

    @Test("a missing meeting model uses its ID for focus and its label for display")
    func missingMeetingModelTargetsTheRightRow() {
        let id = "uninstalled-\(UUID().uuidString)"
        let model = MeetingProviderSnapshot(
            speechProvider: .local, model: id, modelLabel: "Example Model", language: nil, vocabulary: [])
        do {
            try model.validateSpeech()
            Issue.record("Missing model passed preflight")
        } catch {
            #expect(error.localizedDescription.contains("Example Model"))
            #expect(
                SettingsPaneRoute.fix(for: error, account: nil)
                    == .settings(.meetingSettings, focus: .localModel(id)))
        }
    }

    @Test("routable errors map to the pane that fixes them")
    func routableErrorsMapToPane() {
        #expect(SettingsPaneRoute.pane(for: TranscriptionError.missingAPIKey("Groq")) == .apiKeys)
        #expect(SettingsPaneRoute.pane(for: ConfigurationError.invalidCustomBaseURL) == .transcription)
        #expect(SettingsPaneRoute.pane(for: ConfigurationError.localModelNotDownloaded) == .transcription)
        #expect(SettingsPaneRoute.pane(for: ConfigurationError.localModelDownloading(42)) == .transcription)
        #expect(SettingsPaneRoute.pane(for: LLMError.missingAPIKey(provider: "Anthropic")) == .apiKeys)
        #expect(SettingsPaneRoute.pane(for: missingTTSKeyFailure) == .apiKeys)
        #expect(SettingsPaneRoute.pane(for: noVoiceFailure) == .voice)
        #expect(
            SettingsPaneRoute.pane(
                for: EngineFailureMessages.error(
                    for: EngineFailure(
                        module: .stt, kind: .recoverable, code: "missing-api-key", message: "missing")))
                == .apiKeys)
        #expect(
            SettingsPaneRoute.pane(
                for: EngineFailureMessages.error(
                    for: EngineFailure(
                        module: .tts, kind: .recoverable, code: "tts-no-voice", message: "no voice")))
                == .voice)
        let missing = MeetingProviderError.missingLocalModel(id: "org/model", label: "Model")
        #expect(SettingsPaneRoute.pane(for: missing) == .meetingSettings)
        #expect(SettingsPaneRoute.pane(for: MeetingProviderError.invalidRoute("gone")) == .meetingSettings)
        #expect(SettingsPaneRoute.pane(for: HTTPError.server(401, "unauthorized")) == .apiKeys)
        #expect(SettingsPaneRoute.pane(for: HTTPError.server(403, "forbidden")) == .apiKeys)
    }

    @Test("errors settings can't fix map to nil")
    func unroutableErrorsMapToNil() {
        #expect(SettingsPaneRoute.pane(for: HTTPError.server(500, "boom")) == nil)
        #expect(SettingsPaneRoute.pane(for: HTTPError.timedOut) == nil)
        #expect(SettingsPaneRoute.pane(for: TranscriptionError.fileTooLarge) == nil)
    }

    @Test("posting a routable error creates the card with its title and pane")
    func postErrorCreatesCard() throws {
        let center = WidgetCardCenter()
        center.postError(noVoiceFailure)
        let card = try #require(center.errorCard)
        #expect(card.title == noVoiceFailure.localizedDescription)
        #expect(card.raw == noVoiceFailure.localizedDescription)
        #expect(card.detail == nil)
        #expect(card.isExpanded)
        #expect(card.pane == .voice)
    }

    @Test("reposting the same error is a no-op — the card, including postedAt, is unchanged")
    func sameMessageRepostIsNoOp() throws {
        let center = WidgetCardCenter()
        center.postError(noVoiceFailure)
        let first = try #require(center.errorCard)

        center.postError(noVoiceFailure)
        let second = try #require(center.errorCard)

        #expect(second.title == first.title)
        #expect(second.raw == first.raw)
        #expect(second.postedAt == first.postedAt)
    }

    @Test("a different error replaces the card in place")
    func differentMessageReplacesCard() throws {
        let center = WidgetCardCenter()
        center.postError(noVoiceFailure)
        _ = try #require(center.errorCard)

        center.postError(LLMError.missingAPIKey(provider: "Anthropic"))
        let replaced = try #require(center.errorCard)

        #expect(replaced.title == "Anthropic needs an API key")
        #expect(replaced.pane == .apiKeys)
    }

    @Test("an error settings can't fix still posts a card, with no pane to route to")
    func unroutableErrorStillPostsCard() throws {
        let center = WidgetCardCenter()
        center.postError(HTTPError.timedOut)
        let card = try #require(center.errorCard)
        #expect(card.detail == HTTPError.timedOut.localizedDescription)
        #expect(card.pane == nil)
    }

    @Test("a phase headlines the card and folds the error's own title into the detail line")
    func phaseHeadlinesCard() throws {
        let center = WidgetCardCenter()
        let error = HTTPError.server(500, #"{"error": {"message": "The server had an error"}}"#)
        center.postError(error, phase: .transcription)
        let card = try #require(center.errorCard)
        #expect(card.title == "Transcription failed")
        #expect(card.detail == "Server error 500. The provider is having trouble. Try again in a moment.")
        #expect(card.raw == "Transcription failed\n" + (card.detail ?? ""))
        #expect(card.pane == nil)
    }

    @Test("a phased error with no server body details itself with the error's own description")
    func phasedErrorWithoutBodyDetailsItself() throws {
        let center = WidgetCardCenter()
        center.postError(HTTPError.timedOut, phase: .transformation)
        let card = try #require(center.errorCard)
        #expect(card.title == "Transformation failed")
        #expect(card.detail == HTTPError.timedOut.localizedDescription)
    }

    @Test("the same server error out of a different phase replaces the card")
    func samErrorDifferentPhaseReplacesCard() throws {
        let center = WidgetCardCenter()
        center.postError(HTTPError.server(500, "boom"), phase: .transcription)
        let first = try #require(center.errorCard)
        center.postError(HTTPError.server(500, "boom"), phase: .transformation)
        let second = try #require(center.errorCard)
        #expect(first.title == "Transcription failed")
        #expect(second.title == "Transformation failed")
    }

    @Test("history wording names the step, then the provider's own message")
    func historyMessageNamesPhase() {
        let error = HTTPError.server(500, "boom")
        #expect(
            FailurePhase.transcription.historyMessage(error)
                == "Transcription failed — \(error.localizedDescription)")
        #expect(
            FailurePhase.transformation.historyMessage(error)
                == "Transformation failed — \(error.localizedDescription)")
    }

    @Test("dismissError clears the card")
    func dismissErrorClears() throws {
        let center = WidgetCardCenter()
        center.postError(noVoiceFailure)
        center.dismissError(try #require(center.errorCard).id)
        #expect(center.errorCard == nil)
    }

    @Test("clearOnPreflightPass clears the card")
    func clearOnPreflightPassClears() {
        let center = WidgetCardCenter()
        center.postError(noVoiceFailure)
        center.clearOnPreflightPass()
        #expect(center.errorCard == nil)
    }

    @Test("a missing API key posts the error card, routed to API Keys")
    func missingAPIKeyPostsCard() throws {
        let center = WidgetCardCenter()
        center.postError(TranscriptionError.missingAPIKey("Groq"))
        let card = try #require(center.errorCard)
        #expect(card.pane == .apiKeys)
    }

    @Test("a 500 server error posts a pane-less card — the notification is an addition, not the only surface")
    func serverErrorPostsPanelessCard() throws {
        let center = WidgetCardCenter()
        center.postError(HTTPError.server(500, "boom"))
        let card = try #require(center.errorCard)
        #expect(card.title == "Server error 500")
        #expect(card.pane == nil)
    }

    @Test("an error's buttons act only on the error they were drawn for")
    func staleErrorActionsLeaveTheNextErrorAlone() throws {
        let center = WidgetCardCenter()
        center.postError(noVoiceFailure)
        let first = try #require(center.errorCard)
        center.postError(HTTPError.server(500, "boom"))
        let second = try #require(center.errorCard)

        center.dismissError(first.id)
        center.setExpanded(false, for: first.id)
        #expect(center.errorCard == second)
        center.setExpanded(false, for: second.id)
        #expect(center.errorCard?.isExpanded == false)
    }

    @Test("a rejected key names its provider, starts compact and leads to that provider's row")
    func rejectedKeyPointsAtItsProvider() throws {
        let center = WidgetCardCenter()
        let body = #"{"error":{"message":"Incorrect API key provided."}}"#
        center.postError(HTTPError.server(401, body), phase: .transformation, account: KeychainAccounts.openai)
        let card = try #require(center.errorCard)
        #expect(card.title == "Transformation failed")
        #expect(card.detail == "OpenAI rejected the API key. Check the key and try again.")
        #expect(card.raw.contains("Provider: OpenAI\nServer error 401."))
        #expect(card.fix == .settings(.apiKeys, focus: .apiKey(KeychainAccounts.openai)))
        #expect(card.isExpanded == false)
    }

    @Test("a missing key finds the provider's row from the name in the error")
    func missingKeyFindsItsRow() throws {
        let center = WidgetCardCenter()
        center.postError(LLMError.missingAPIKey(provider: "Anthropic"))
        #expect(
            try #require(center.errorCard).fix == .settings(.apiKeys, focus: .apiKey(KeychainAccounts.anthropic)))
        center.postError(TranscriptionError.missingAPIKey("xAI Grok"))
        #expect(try #require(center.errorCard).fix == .settings(.apiKeys, focus: .apiKey(KeychainAccounts.xai)))
    }

    @Test("a denied microphone opens the system's privacy settings; other failures start open")
    func microphoneDenialRoutesToPrivacy() throws {
        let center = WidgetCardCenter()
        let denied = EngineFailure(module: .audioInput, kind: .recoverable, code: "mic-denied", message: "denied")
        center.postError(EngineFailureMessages.error(for: denied))
        let card = try #require(center.errorCard)
        #expect(card.title == "Microphone access is off")
        #expect(card.fix == .microphoneAccess)
        #expect(card.isExpanded == false)
        center.postError(HTTPError.server(500, "boom"), phase: .transcription)
        #expect(center.errorCard?.isExpanded == true)
        #expect(center.errorCard?.fix == nil)
    }

    @Test("a microphone permission timeout offers privacy settings with distinct copy")
    func microphonePermissionTimeoutRoutesToPrivacy() throws {
        let timeout = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "mic-permission-timeout", message: "engine detail")
        #expect(SettingsPaneRoute.fix(for: timeout, account: nil) == .microphoneAccess)
        let center = WidgetCardCenter()
        center.postError(EngineFailureMessages.error(for: timeout))
        let card = try #require(center.errorCard)
        #expect(card.title == "Microphone permission timed out")
        #expect(card.detail?.contains("Privacy & Security → Microphone") == true)
        #expect(card.fix == .microphoneAccess)
        #expect(card.isExpanded == false)
    }

    @Test("a closed lid names the cause and opens Recording settings")
    func closedLidRoutesToRecording() throws {
        let center = WidgetCardCenter()
        #expect(EngineFailureMessages.isClosedLid(EngineFailureMessages.error(for: BuiltInMicrophone.lidClosedFailure)))
        center.postError(EngineFailureMessages.error(for: BuiltInMicrophone.lidClosedFailure))
        let card = try #require(center.errorCard)
        #expect(card.title == "Microphone unavailable")
        #expect(card.detail == EngineFailureMessages.lidClosedMessage)
        #expect(card.pane == .recording)
    }

    @Test(
        "shared engine failures show actionable app copy without a permission fix",
        arguments: [
            (ModuleKind.audioInput, "input-busy", "The microphone is in use. Try again in a moment."),
            (.stt, "stt-suspicious-blank", "Speech was detected, but no words came back."),
        ])
    func sharedEngineFailuresUseAppCopy(module: ModuleKind, code: String, message: String) throws {
        let failure = EngineFailure(module: module, kind: .recoverable, code: code, message: "engine detail")
        let error = EngineFailureMessages.error(for: failure)
        #expect(error.localizedDescription == message)
        let center = WidgetCardCenter()
        center.postError(error, phase: module == .stt ? .transcription : nil)
        let card = try #require(center.errorCard)
        #expect(card.detail == message)
        #expect(card.raw.contains(message))
        #expect(card.fix == nil)
    }

    @Test(
        "audio interruptions show the next step while retaining the original engine diagnostic",
        arguments: [
            (
                ModuleKind.audioInput, "input-audio-overflow",
                "The recording stopped because the audio buffer filled up. Start a new recording."
            ),
            (
                .audioInput, "timestamped-input-overflow",
                "The recording stopped because the audio buffer filled up. Start a new recording."
            ),
            (
                .stt, "stt-audio-overflow",
                "The audio buffer filled up during transcription. Try a shorter recording."
            ),
            (
                .audioInput, "input-capture-ended",
                "The microphone stopped sending audio unexpectedly. Start a new recording."
            ),
        ])
    func audioInterruptionsUseAppCopy(module: ModuleKind, code: String, message: String) throws {
        let failure = EngineFailure(
            module: module, kind: .recoverable, code: code, message: "synthetic engine detail",
            underlying: "synthetic underlying detail")
        let error = EngineFailureMessages.error(for: failure)
        #expect(error.localizedDescription == message)
        #expect(error.failure == failure)
        #expect(ErrorPresenter.transcriptionMessage(for: failure) == message)

        let center = WidgetCardCenter()
        center.postError(failure, phase: module == .stt ? .transcription : nil)
        let card = try #require(center.errorCard)
        #expect(card.detail == message)
        #expect(card.raw.contains(message))
        #expect(!card.raw.contains("synthetic"))
        #expect(card.fix == nil)
    }

    @Test("whatever a provider or custom route echoes back stays off the card and out of the copied text")
    func providerTextNeverReachesTheCard() throws {
        let echo = "q7 echoed https://user:pass@host.example/q7/v1?token=abc123"
        func failure(_ module: ModuleKind, _ code: String) -> EngineFailureError {
            EngineFailureMessages.error(
                for: EngineFailure(module: module, kind: .recoverable, code: code, message: echo, underlying: echo))
        }
        let errors: [any Error] = [
            HTTPError.server(401, echo), HTTPError.server(500, #"{"error":{"message":"\#(echo)"}}"#),
            HTTPError.unexpectedBody(endpoint: echo, body: echo), LLMError.blocked(echo),
            PartialTranscriptionError(message: echo), failure(.stt, "http-401"), failure(.stt, "http-500"),
            failure(.session, "http-500"), failure(.stt, "network"), failure(.stt, "stt-timeout"),
            failure(.tts, "bad-response"), failure(.stt, "stt-part-failed"), failure(.stt, "stt-realtime-failed"),
        ]
        for error in errors {
            for phase in [FailurePhase.transcription, nil] {
                let center = WidgetCardCenter()
                center.postError(error, phase: phase, account: KeychainAccounts.custom)
                let card = try #require(center.errorCard)
                for text in [card.title, card.detail ?? "", card.raw] {
                    for part in ["q7", "echoed", "user:pass", "host.example", "abc123"] {
                        #expect(!text.contains(part), "\(error) reached the card as \(text)")
                    }
                }
            }
        }
    }

    @Test("Copy error names the step, provider, status and next action in the app's own words")
    func copiedDiagnosticStaysActionable() throws {
        let center = WidgetCardCenter()
        let limited = EngineFailure(
            module: .stt, kind: .recoverable, code: "http-429", message: "untrusted", retryAfterSeconds: 12,
            retryable: true)
        center.postError(limited, phase: .transcription, account: KeychainAccounts.groq)
        #expect(
            center.errorCard?.raw
                == "Transcription failed\nProvider: Groq\nServer error 429. The provider’s rate limit was reached. Try again in 12 s."
        )
        center.postError(
            HTTPError.server(429, #"{"error":{"code":"insufficient_quota"}}"#), phase: .transformation,
            account: KeychainAccounts.openai)
        #expect(
            center.errorCard?.detail
                == "Server error 429. The provider’s quota is used up. Check your plan and billing.")
    }

    @Test(
        "a retry wait is shown rounded up, and left out when it cannot be a number of seconds",
        arguments: [
            (11.2, " Try again in 12 s."), (9_223_372_036_854_775_808, ""), (.greatestFiniteMagnitude, ""),
            (.infinity, ""), (.nan, ""), (-5, ""),
        ])
    func retryWait(seconds: Double, suffix: String) {
        let center = WidgetCardCenter()
        center.postError(
            EngineFailure(
                module: .stt, kind: .recoverable, code: "http-429", message: "limited", retryAfterSeconds: seconds,
                retryable: true),
            phase: .transcription)
        #expect(center.errorCard?.detail == "Server error 429. The provider’s rate limit was reached." + suffix)
    }

    @Test("an engine message the app wrote itself is shown as written")
    func appWrittenEngineMessagesSurvive() throws {
        let center = WidgetCardCenter()
        let short = EngineFailure(
            module: .stt, kind: .recoverable, code: "stt-audio-too-short",
            message: "Parakeet needs at least 1 s of audio.")
        center.postError(short, phase: .transcription)
        #expect(center.errorCard?.detail == short.message)
        #expect(center.errorCard?.raw == short.message)
    }

    @Test("the same rejection from another provider replaces the card and points at that provider")
    func sameTextFromAnotherProviderReplacesTheCard() throws {
        let center = WidgetCardCenter()
        let error = HTTPError.server(403, "forbidden")
        center.postError(error, phase: .transcription, account: KeychainAccounts.groq)
        let first = try #require(center.errorCard)
        center.postError(error, phase: .transcription, account: KeychainAccounts.openai)
        let second = try #require(center.errorCard)
        #expect(second.title == first.title)
        #expect(second.detail == first.detail)
        #expect(second.id != first.id)
        #expect(second.fix == .settings(.apiKeys, focus: .apiKey(KeychainAccounts.openai)))
    }

    @Test("a history failure is named as one instead of as a storage error")
    func historyHeadline() throws {
        let center = WidgetCardCenter()
        center.postError(CocoaError(.fileWriteOutOfSpace), headline: "History couldn’t be saved")
        let card = try #require(center.errorCard)
        #expect(card.title == "History couldn’t be saved")
        #expect(card.detail?.isEmpty == false)
    }
}
