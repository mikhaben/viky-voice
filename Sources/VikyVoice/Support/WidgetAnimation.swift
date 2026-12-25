import AppKit

@MainActor
struct WidgetAnimationInput {
    let state: WidgetVisualState
    let levelProvider: (() -> Float)?
    let isParked: Bool

    init(state: WidgetVisualState, levelProvider: (() -> Float)? = nil, isParked: Bool = false) {
        self.state = state
        self.levelProvider = levelProvider
        self.isParked = isParked
    }

    static let parked = WidgetAnimationInput(state: .paused, isParked: true)

    var isVoiceReactive: Bool {
        state.isVoiceReactive && levelProvider != nil
    }
}

@MainActor
protocol WidgetAnimationComponent: AnyObject {
    var contentView: NSView { get }
    func update(_ input: WidgetAnimationInput)
}

extension WidgetAnimationComponent where Self: NSView {
    var contentView: NSView { self }
}

struct StateColor: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    func mixed(toward other: StateColor, fraction: Double) -> StateColor {
        let f = min(1, max(0, fraction))
        return StateColor(
            red: red + (other.red - red) * f,
            green: green + (other.green - green) * f,
            blue: blue + (other.blue - blue) * f)
    }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

@MainActor
enum WidgetAnimationPalette {
    static let idle = StateColor(red: 0.553, green: 0.584, blue: 0.643)
    static let starting = idle
    static let startingSlowly = StateColor(red: 0.94, green: 0.69, blue: 0.28)
    static let recording = StateColor(red: 0.64, green: 0.44, blue: 1.00)
    static let emberCapture = StateColor(red: 1.00, green: 0.025, blue: 0.095)
    static let processing = StateColor(red: 0.19, green: 1.00, blue: 0.72)
    static let speaking = StateColor(red: 0.06, green: 0.78, blue: 1.00)
    static let paused = StateColor(red: 0.43, green: 0.43, blue: 0.57)
    static let cancellation = StateColor(red: 1.00, green: 0.31, blue: 0.31)

    static func color(for state: WidgetVisualState, style: WidgetStyle) -> StateColor {
        style == .ember && (state == .recording || state == .listening) ? emberCapture : color(for: state)
    }

    static func color(for state: WidgetVisualState) -> StateColor {
        switch state {
        case .idle: idle
        case .starting: starting
        case .startingSlowly: startingSlowly
        case .listening, .recording: recording
        case .processing, .processingStalled: processing
        case .speaking: speaking
        case .paused: paused
        case .cancelled: cancellation
        }
    }
}
