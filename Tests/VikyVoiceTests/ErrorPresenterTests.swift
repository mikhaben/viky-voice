import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

/// `ErrorPresenter.present(_:)` and `humanMessage(fromBody:)` — the JSON shapes real provider
/// error bodies come back in, and the split between a widget card's short title/muted detail and
/// the untouched `raw` description used for copying.
struct ErrorPresenterTests {
    // MARK: - humanMessage(fromBody:)

    @Test("xAI's flat error string is extracted")
    func xAIFlatErrorString() {
        let body =
            #"{"code":"The caller does not have permission to execute the specified operation","error":"Your newly created team doesn't have any credits or licenses yet. You can purchase those on https://console.x.ai/..."}"#
        #expect(
            ErrorPresenter.humanMessage(fromBody: body)
                == "Your newly created team doesn't have any credits or licenses yet. You can purchase those on https://console.x.ai/..."
        )
    }

    @Test("OpenAI's nested error.message is extracted")
    func openAINestedErrorMessage() {
        let body = #"{"error": {"message": "Invalid API key provided", "type": "invalid_request_error"}}"#
        #expect(ErrorPresenter.humanMessage(fromBody: body) == "Invalid API key provided")
    }

    @Test("a flat top-level message is extracted")
    func flatMessage() {
        let body = #"{"message": "Rate limit exceeded"}"#
        #expect(ErrorPresenter.humanMessage(fromBody: body) == "Rate limit exceeded")
    }

    @Test("a flat detail string is extracted")
    func flatDetailString() {
        let body = #"{"detail": "Invalid API key"}"#
        #expect(ErrorPresenter.humanMessage(fromBody: body) == "Invalid API key")
    }

    @Test("a nested detail.message is extracted")
    func nestedDetailMessage() {
        let body = #"{"detail": {"message": "Voice not found", "status": "voice_not_found"}}"#
        #expect(ErrorPresenter.humanMessage(fromBody: body) == "Voice not found")
    }

    @Test("a non-JSON body yields nil")
    func nonJSONBodyYieldsNil() {
        #expect(ErrorPresenter.humanMessage(fromBody: "rate limited — try again shortly") == nil)
    }

    @Test("a 429's trailing retry suffix after the JSON body doesn't block extraction")
    func trailingRetrySuffixTolerated() {
        let body = #"{"error": "insufficient_quota"} (retry in 30s)"#
        #expect(ErrorPresenter.humanMessage(fromBody: body) == "insufficient_quota")
    }

    @Test("whitespace and newlines collapse to single spaces")
    func whitespaceCollapses() {
        let body = #"{"message": "Line one\n\n  Line   two"}"#
        #expect(ErrorPresenter.humanMessage(fromBody: body) == "Line one Line two")
    }

    // MARK: - present(_:)

    @Test("an HTTPError.server with a humanizable body splits title/detail/raw")
    func httpErrorHumanizedBody() {
        let error = HTTPError.server(403, #"{"error": {"message": "Invalid API key provided"}}"#)
        let presented = ErrorPresenter.present(error)
        #expect(presented.title == "Server error 403")
        #expect(presented.detail == "Invalid API key provided")
        #expect(presented.raw == error.localizedDescription)
    }

    @Test("an HTTPError.server with a non-JSON body falls back to the body text as detail")
    func httpErrorNonJSONBodyFallsBackToBody() {
        let error = HTTPError.server(500, "rate limited — try again shortly")
        let presented = ErrorPresenter.present(error)
        #expect(presented.title == "Server error 500")
        #expect(presented.detail == "rate limited — try again shortly")
        #expect(presented.raw == error.localizedDescription)
    }

    @Test("a non-HTTP error keeps today's single-line behavior")
    func nonHTTPErrorIsSingleLine() {
        let error = EngineFailure(
            module: .tts, kind: .recoverable, code: "tts-no-voice", message: "No voice selected.")
        let presented = ErrorPresenter.present(error)
        #expect(presented.title == error.localizedDescription)
        #expect(presented.detail == nil)
        #expect(presented.raw == error.localizedDescription)
    }

    @Test("engine failures use the app bridge's product wording")
    func engineFailureUsesBridgeMessage() {
        let failure = EngineFailure(
            module: .tts,
            kind: .recoverable,
            code: "tts-no-voice",
            message: "engine detail")
        let error = EngineFailureMessages.error(for: failure)
        let presented = ErrorPresenter.present(error)
        #expect(presented.title == "engine detail")
        #expect(presented.detail == nil)
        #expect(presented.raw == error.localizedDescription)
    }

    // MARK: - transcriptionMessage(for:)

    @Test("a damaged-recording CoreAudio error is named in user language")
    func transcriptionMessageNamesDamagedRecording() {
        // code 1954115647 is 'typ?' — the ExtAudioFileOpenURL result on the three real 1-byte
        // corrupt `.m4a` files. Surfacing it as "damaged" rather than a raw bridged NSError is the
        // fix this method exists to provide.
        let error = NSError(
            domain: "com.apple.coreaudio.avfaudio", code: 1_954_115_647,
            userInfo: [NSLocalizedDescriptionKey: "ExtAudioFileOpenURL: typ?"])
        #expect(
            ErrorPresenter.transcriptionMessage(for: error)
                == "The recording file is damaged and can't be read — record it again or delete it.")
    }

    @Test("an audio EngineFailure uses the shared user wording")
    func transcriptionMessageUsesEngineFailureWording() {
        let failure = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "mic-denied", message: "raw engine text")
        #expect(
            ErrorPresenter.transcriptionMessage(for: failure)
                == "Microphone access was denied. Enable it in System Settings → Privacy & Security → Microphone.")
    }

    @Test("an EngineFailure with an HTTP status appends it")
    func transcriptionMessageAppendsHTTPStatus() {
        // `httpStatus` is derived from an `http-` code prefix (EngineFailure.httpStatus is computed,
        // not stored), so the code carries the status the wire error would carry.
        let failure = EngineFailure(
            module: .stt, kind: .recoverable, code: "http-503", message: "boom")
        #expect(ErrorPresenter.transcriptionMessage(for: failure) == "boom (HTTP 503)")
    }

    @Test("a non-engine network error falls back to its own localized description")
    func transcriptionMessageFallsBackForPlainError() {
        let error = URLError(.timedOut)
        #expect(ErrorPresenter.transcriptionMessage(for: error) == error.localizedDescription)
    }
}
