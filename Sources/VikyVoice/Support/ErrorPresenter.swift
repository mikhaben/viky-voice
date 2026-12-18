import Foundation
import VikyEngineCore

/// The pipeline step a failure came out of. A provider's own message says *why* something broke but
/// never *what* broke — the same "Server error 500" reads identically whether transcription or the
/// transformation produced it, which leaves the user unable to tell whether any words were captured.
/// Threading this through the presenter puts the step in the headline of every surface that shows a
/// failure: the widget card, the notification, and the history entry.
enum FailurePhase: String {
    case transcription = "Transcription"
    case transformation = "Transformation"
    /// The paste/clipboard step: the words exist but never landed.
    case delivery = "Delivery"

    /// The headline — "Transcription failed".
    var failedLabel: String { "\(rawValue) failed" }

    /// The history entry's `errorMessage`: the step that failed, then the provider's own message —
    /// run through `ErrorPresenter.transcriptionMessage` so an engine failure keeps its HTTP status and
    /// a damaged-recording file is named in user language rather than as an opaque bridged error.
    func historyMessage(_ error: any Error) -> String {
        "\(failedLabel) — \(ErrorPresenter.transcriptionMessage(for: error))"
    }
}

/// Turns a thrown error into what the widget error card and failure notifications show: a short
/// `title`, an optional single-line `detail`, and `raw` — the untouched, potentially verbose
/// description used for copying and as `detail`'s fallback. Pure and `nonisolated` — no UI, no I/O.
enum ErrorPresenter {
    /// Presents `error` for display, headlined by `phase` when the failure came from a pipeline step.
    ///
    /// Without a phase, every case but `HTTPError.server` is a single line: `title` is
    /// `error.localizedDescription`, `detail` is nil, `raw` matches `title`.
    ///
    /// `HTTPError.server(code, body)` is the one shape worth splitting. `HTTPClient` deliberately
    /// keeps its `errorDescription` verbose ("Server error N: <body>") because the history list and
    /// the Settings panes want the full text — that formatting is reproduced here as `raw` rather
    /// than changed at the source. `title` becomes a short "Server error N", and `detail` is the
    /// body run through `humanMessage(fromBody:)`: a single-line, human sentence pulled out of the
    /// provider's own JSON error shape when one is recognized, or the raw body text otherwise —
    /// `detail` is never worse than what the card showed before this existed.
    ///
    /// With a phase, the headline becomes "<Phase> failed" and the error's own title folds down into
    /// `detail` ahead of the humanized sentence, so nothing that was shown before is lost — the card
    /// reads "Transcription failed" / "Server error 500 — <provider's message>". `raw` is untouched
    /// either way: it is what the copy button writes.
    static func present(_ error: any Error, phase: FailurePhase? = nil)
        -> (title: String, detail: String?, raw: String)
    {
        let base = presentError(error)
        guard let phase else { return base }
        return (
            title: phase.failedLabel,
            detail: base.detail.map { "\(base.title) — \($0)" } ?? base.title,
            raw: base.raw
        )
    }

    static func transcriptionMessage(for error: any Error) -> String {
        if let failure = (error as? EngineFailure) ?? (error as? EngineFailureError)?.failure {
            var message = EngineFailureMessages.userMessage(for: failure)
            if let status = failure.httpStatus {
                message += " (HTTP \(status))"
            }
            return message
        }
        if (error as NSError).domain == "com.apple.coreaudio.avfaudio" {
            return "The recording file is damaged and can't be read — record it again or delete it."
        }
        return error.localizedDescription
    }

    private static func presentError(_ error: any Error) -> (title: String, detail: String?, raw: String) {
        let raw = error.localizedDescription
        guard case HTTPError.server(let code, let body) = error else {
            return (title: raw, detail: nil, raw: raw)
        }
        return (title: "Server error \(code)", detail: humanMessage(fromBody: body) ?? body, raw: raw)
    }

    /// Extracts a human sentence from a server's JSON error body, trying each known provider shape
    /// in turn and returning the first non-empty match with internal whitespace (including
    /// newlines) collapsed to single spaces:
    ///
    ///   a. `{"error": {"message": "..."}}`            — OpenAI, Google
    ///   b. `{"error": "..."}`                          — xAI
    ///   c. `{"message": "..."}`
    ///   d. `{"detail": "..."}` / `{"detail": {"message": "..."}}` — ElevenLabs / FastAPI
    ///
    /// Returns nil when the body doesn't match one of these shapes — including a body that isn't
    /// JSON at all — so the caller can fall back to the raw body text.
    static func humanMessage(fromBody body: String) -> String? {
        guard let object = jsonObject(from: body) else { return nil }
        if let nested = object["error"] as? [String: Any], let message = collapse(nested["message"] as? String) {
            return message
        }
        if let message = collapse(object["error"] as? String) {
            return message
        }
        if let message = collapse(object["message"] as? String) {
            return message
        }
        if let message = collapse(object["detail"] as? String) {
            return message
        }
        if let nested = object["detail"] as? [String: Any], let message = collapse(nested["message"] as? String) {
            return message
        }
        return nil
    }

    /// `body` parsed as a JSON object. `HTTPClient` appends a " (retry in Ns)" suffix after a
    /// 429's body, so a raw parse failure gets one retry truncated back to the last `}` before
    /// giving up — anything that still doesn't parse (not JSON, or a JSON array/scalar rather than
    /// an object) returns nil.
    private static func jsonObject(from body: String) -> [String: Any]? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let object = parseObject(trimmed) { return object }
        guard let lastBrace = trimmed.lastIndex(of: "}") else { return nil }
        return parseObject(String(trimmed[...lastBrace]))
    }

    private static func parseObject(_ string: String) -> [String: Any]? {
        guard let data = string.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Collapses internal whitespace/newlines to single spaces; nil for a missing or now-empty
    /// string, so a shape whose value is present but blank falls through to the next one.
    private static func collapse(_ string: String?) -> String? {
        guard let string else { return nil }
        let collapsed = string.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }
}
