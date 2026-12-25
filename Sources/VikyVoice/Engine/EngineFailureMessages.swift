import Foundation
import VikyEngineCore

/// App-facing wording and routing data for an engine failure.
struct EngineFailureError: LocalizedError {
    let failure: EngineFailure

    var errorDescription: String? {
        EngineFailureMessages.userMessage(for: failure)
    }
}

enum EngineFailureMessages {
    static let micDeniedMessage =
        "Microphone access was denied. Enable it in System Settings → Privacy & Security → Microphone."
    static let micPermissionTimeoutTitle = "Microphone permission timed out"
    static let micPermissionTimeoutMessage =
        "The microphone permission request timed out. Check System Settings → Privacy & Security → Microphone, then try again."
    static let noInputDeviceMessage = "No microphone input device is available."
    static let lidClosedCode = "input-lid-closed"
    static let lidClosedMessage =
        "The MacBook’s microphone is off while the lid is closed. Open the lid or connect another microphone."
    static let inputDeviceChangedCode = "input-device-changed"
    static let meetingProcessUnavailableMessage =
        "Mac audio capture couldn’t start. Quit and reopen Viky Voice, then start the meeting again."

    static func audioInterruptionMessage(for code: String) -> String? {
        switch code {
        case "input-audio-overflow", "timestamped-input-overflow":
            "The recording stopped because the audio buffer filled up. Start a new recording."
        case "stt-audio-overflow":
            "The audio buffer filled up during transcription. Try a shorter recording."
        case "input-capture-ended":
            "The microphone stopped sending audio unexpectedly. Start a new recording."
        case inputDeviceChangedCode:
            "The microphone changed. Check Microphone in Recording settings and try again."
        default:
            nil
        }
    }

    static func userMessage(for failure: EngineFailure) -> String {
        switch failure.code {
        case "mic-denied":
            micDeniedMessage
        case "mic-permission-timeout":
            micPermissionTimeoutMessage
        case "meeting-process-object-unavailable":
            meetingProcessUnavailableMessage
        case "input-busy":
            "The microphone is in use. Try again in a moment."
        case "no-input-device":
            noInputDeviceMessage
        case lidClosedCode:
            lidClosedMessage
        case "stt-suspicious-blank":
            "Speech was detected, but no words came back."
        case "speech-route-missing":
            "Audio input isn't available — the system speech route is missing."
        default:
            audioInterruptionMessage(for: failure.code) ?? failure.message
        }
    }

    static func isClosedLid(_ error: any Error) -> Bool {
        (error as? EngineFailureError)?.failure.code == lidClosedCode
    }

    static func error(for failure: EngineFailure) -> EngineFailureError {
        EngineFailureError(failure: failure)
    }
}
