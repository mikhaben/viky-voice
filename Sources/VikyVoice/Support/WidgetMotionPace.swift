import Foundation

@MainActor
struct WidgetMotionPace {
    static let firstStep = 1.0 / 60
    static let tintDuration = 0.34
    private static let cancellationTintDuration = 0.18
    private static let idleLevel = 0.092
    private static let idleDrift = 0.041
    private static let fluidSpeechGain = 0.76
    private static let fluidSpeechRelease: Float = 0.07

    let style: WidgetStyle
    private(set) var tint = WidgetAnimationPalette.idle
    private var tintStart = WidgetAnimationPalette.idle
    private var tintGoal: StateColor?
    private var tintElapsed = 0.0
    private(set) var signal = WidgetVoiceSignal()
    private var work = 0.0
    private var ambient = 1.0
    private var hearing = 0.0
    private var facing = WidgetGlide(1)
    private var grip = WidgetGlide(0)
    private var shudder = WidgetShudder.none
    private var shudderedAt = 0.0
    private var tempo = WidgetVisualState.idle.tempo
    private var breath = 0.0
    private var restarts = true

    init(style: WidgetStyle) { self.style = style }

    mutating func restart() { restarts = true }

    var isTintMoving: Bool { tintGoal.map { tint != $0 } ?? false }

    mutating func setTint(_ color: StateColor) {
        tint = color
        tintStart = color
        tintGoal = color
        tintElapsed = 0
    }

    mutating func enter(_ state: WidgetVisualState, at time: Double) {
        if state == .cancelled { shudderedAt = time }
    }

    mutating func frame(
        _ input: WidgetAnimationInput, after elapsed: Double, at time: Double, reduced: Bool
    ) -> WidgetMotionFrame {
        let restarts = restarts
        let state = input.state
        let voiced = input.isVoiceReactive
        let softensFluidSpeech = style == .fluid && !reduced
        let motionElapsed = softensFluidSpeech && voiced ? min(elapsed, 2 * Self.firstStep) : elapsed
        func ease(_ rate: Double) -> Double { restarts ? 1 : 1 - exp(-motionElapsed * rate) }
        breath += elapsed
        if restarts || reduced {
            grip.jump(to: 0)
            facing.jump(to: state == .speaking ? -1 : 1)
        } else {
            grip.follow(state == .cancelled ? 1 : 0, rate: 40, elapsed: motionElapsed)
            facing.follow(state == .speaking ? -1 : 1, rate: 12, elapsed: motionElapsed)
        }
        shudder = WidgetShudder(age: time - shudderedAt, grip: min(1, max(0, grip.value)))
        let blend = reduced ? 1 : ease(12)
        work += ((state.isWorking ? 1 : 0) - work) * blend
        let opening = reduced ? 1 : ease(18)
        ambient += ((state.isAmbient ? 1 : 0) - ambient) * opening
        hearing += ((voiced ? 1 : 0) - hearing) * opening
        let target = level(for: input, reduced: reduced)
        let heard = voiced ? signal.level + Float(hearing) * (target - signal.level) : target
        let release = softensFluidSpeech && voiced ? Self.fluidSpeechRelease : WidgetVoiceSignal.defaultRelease
        signal.follow(heard, voiced: voiced, elapsed: restarts ? 1 : motionElapsed, release: release)
        tempo += (state.tempo - tempo) * ease(8)
        followTint(for: state, after: elapsed)
        self.restarts = false
        let level = Double(signal.level)
        let speech = softensFluidSpeech ? (voiced ? 1 : hearing) : 0
        let aboveIdle = max(0, level - (Self.idleLevel + Self.idleDrift))
        let displayedLevel = level - speech * (1 - Self.fluidSpeechGain) * aboveIdle
        return WidgetMotionFrame(
            elapsed: motionElapsed, tempo: tempo, level: displayedLevel, bands: signal.bands, work: work,
            ambient: ambient, shudder: shudder, facing: facing.value, tint: tint, restarts: restarts, reduced: reduced)
    }

    private mutating func followTint(for state: WidgetVisualState, after elapsed: Double) {
        let goal = WidgetAnimationPalette.color(for: state, style: style)
        guard let tintGoal else {
            setTint(goal)
            return
        }
        if goal != tintGoal {
            tintStart = tint
            self.tintGoal = goal
            tintElapsed = 0
        }
        guard tint != goal else { return }
        tintElapsed += state == .cancelled ? min(elapsed, 2 * Self.firstStep) : elapsed
        let duration = state == .cancelled ? Self.cancellationTintDuration : Self.tintDuration
        let progress = min(1, tintElapsed / duration)
        tint = progress == 1 ? goal : tintStart.mixed(toward: goal, fraction: progress * progress * (3 - 2 * progress))
    }

    private func level(for input: WidgetAnimationInput, reduced: Bool) -> Float {
        switch input.state {
        case .speaking: min(1, max(0, input.levelProvider?() ?? 0))
        case .recording, .listening:
            WidgetVoiceSignal.normalizedMicrophone(input.levelProvider?() ?? AudioLevelMath.unmeteredPeakLevel)
        case .startingSlowly: reduced ? 0.27 : Float(0.27 + 0.13 * cos(6.4 * breath))
        case .idle, .starting: Float(Self.idleLevel + (reduced ? 0 : Self.idleDrift * sin(1.1 * breath)))
        case .paused: 0.095
        case .cancelled: Float(0.08 + 0.46 * shudder.strength * (0.8 + 0.2 * sin(42 * shudder.age)))
        case .processing, .processingStalled: 0
        }
    }
}
