import CoreGraphics

enum WidgetStyle: String, CaseIterable, Identifiable, Hashable, Sendable {
    case fluid = "pulse"
    case matrix
    case voiceBars = "verticalEqualizer"
    case voiceWave = "equalizer"
    case ember
    var id: Self { self }
    var label: String {
        switch self {
        case .fluid: "Fluid"
        case .matrix: "Matrix"
        case .voiceBars: "Voice Bars"
        case .voiceWave: "Voice Wave"
        case .ember: "Ember"
        }
    }

    var widgetSize: CGSize {
        switch self {
        case .voiceWave: CGSize(width: 82, height: 40)
        case .voiceBars: CGSize(width: 76, height: 40)
        case .matrix: CGSize(width: 66, height: 40)
        case .fluid, .ember: CGSize(width: 40, height: 40)
        }
    }

    var cornerRadius: CGFloat { widgetSize.height / 2 }
}

enum WidgetVisualState: Equatable, CaseIterable, Sendable {
    case idle
    case listening
    case starting
    case startingSlowly
    case recording
    case processing
    case processingStalled
    case speaking
    case paused
    case cancelled

    var isVoiceReactive: Bool {
        self == .recording || self == .listening || self == .speaking
    }

    var isStill: Bool { self == .paused }

    var isAmbient: Bool { self == .idle || self == .starting || self == .paused || self == .cancelled }

    var isWorking: Bool { self == .processing || self == .processingStalled }

    var tempo: Double {
        switch self {
        case .processingStalled: 0.6
        case .paused: 0
        case .idle, .listening, .starting, .startingSlowly, .recording, .processing, .speaking, .cancelled: 1
        }
    }
}
