import Foundation

/// Speech request failures that remain app-facing after provider-specific synthesis moves into the engine.
enum SpeechPlaybackError: Error, LocalizedError {
    case superseded
    case admissionClosed
    case sessionEnded

    var errorDescription: String? {
        switch self {
        case .superseded:
            "This spoken reply was superseded by a newer one before it could play."
        case .admissionClosed:
            "Speech is stopping and this reply was not admitted."
        case .sessionEnded:
            "Speech stopped after an error. Quit and reopen Viky Voice to use it again."
        }
    }
}

/// How a speech request joins the coordinator's engine session.
enum SpeechRequestMode {
    case enqueue
    case interrupt
}

/// The outcome returned to a caller that accepted a speech request.
enum SpeakResult: Sendable {
    case playing
    case queued(position: Int)
    case queueFull
}
