import Foundation

enum MicrophoneError: LocalizedError {
    case cannotAddInput
    case noAudioSamples

    var errorDescription: String? {
        switch self {
        case .cannotAddInput:
            "Could not connect to the selected microphone."
        case .noAudioSamples:
            "The microphone connected but produced no audio. It may be unavailable to Viky Voice."
        }
    }
}
