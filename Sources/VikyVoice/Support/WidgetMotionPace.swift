import Foundation

struct WidgetMotionPace: Sendable {
    static let firstStep = 1.0 / 60
    static let tintDuration = 0.34
    private static let cancellationTintDuration = 0.18
    private static let idleLevel = 0.092
    private static let idleDrift = 0.041
    private static let fluidSpeechGain = 0.76

    private static func fluidSpeechFollow(for finish: WidgetFinish) -> WidgetVoiceSignal.Follow {
        switch finish {
        case .glow: .init(attack: WidgetVoiceSignal.Follow.standard.attack, release: 0.07)
        case .ink: .init(attack: 0.045, release: 0.11)
        }
    }

    let style: WidgetStyle
    private(set) var theme: WidgetTheme
    var finish: WidgetFinish { theme.finish }
    private(set) var tint: StateColor
    private(set) var inkTone: InkTone
    private var tintStart: StateColor
    private var tintGoal: StateColor?
    private var inkToneStart: InkTone
    private var inkToneGoal: InkTone?
    private var tintFromState: WidgetVisualState?
    private var tintGoalState: WidgetVisualState?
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

    init(style: WidgetStyle, theme: WidgetTheme) {
        self.style = style
        self.theme = theme
        let idle = theme.motionColors.idle
        let idleTone = theme.inkPalette.idle
        tint = idle
        tintStart = idle
        inkTone = idleTone
        inkToneStart = idleTone
    }

    init(style: WidgetStyle, finish: WidgetFinish = .glow) {
        self.init(style: style, theme: WidgetTheme.forFinish(finish))
    }

    mutating func setTheme(_ next: WidgetTheme, for state: WidgetVisualState) {
        let sameFinish = next.finish == theme.finish
        let wasMoving = isTintMoving
        theme = next
        if sameFinish, wasMoving, let fromState = tintFromState {
            let duration = state == .cancelled ? Self.cancellationTintDuration : Self.tintDuration
            let progress = min(1, tintElapsed / duration)
            let eased = progress * progress * (3 - 2 * progress)
            let startColor = next.motionColors.color(for: fromState, style: style)
            let goalColor = next.motionColors.color(for: state, style: style)
            tintStart = startColor
            tintGoal = goalColor
            tintGoalState = state
            tint = startColor.mixed(toward: goalColor, fraction: eased)
            if next.finish == .ink {
                let startTone = next.inkPalette.tone(for: fromState, style: style)
                let goalTone = next.inkPalette.tone(for: state, style: style)
                inkToneStart = startTone
                inkToneGoal = goalTone
                inkTone = startTone.mixed(toward: goalTone, fraction: eased)
            }
            return
        }
        setStateColors(for: state)
    }

    mutating func setStateColors(for state: WidgetVisualState) {
        let color = theme.motionColors.color(for: state, style: style)
        let tone = theme.inkPalette.tone(for: state, style: style)
        tint = color
        tintStart = color
        tintGoal = color
        inkTone = tone
        inkToneStart = tone
        inkToneGoal = tone
        tintFromState = state
        tintGoalState = state
        tintElapsed = 0
    }

    mutating func restart() { restarts = true }

    var isTintMoving: Bool {
        (tintGoal.map { tint != $0 } ?? false)
            || (finish == .ink && (inkToneGoal.map { inkTone != $0 } ?? false))
    }

    mutating func setTint(_ color: StateColor) {
        tint = color
        tintStart = color
        tintGoal = color
        tintFromState = nil
        tintGoalState = nil
        if finish == .ink {
            let tone = theme.inkPalette.tone(matchingBody: color)
            inkTone = tone
            inkToneStart = tone
            inkToneGoal = tone
        }
        tintElapsed = 0
    }

    mutating func enter(_ state: WidgetVisualState, at time: Double) {
        if state == .cancelled { shudderedAt = time }
    }

    @MainActor
    mutating func frame(
        _ input: WidgetAnimationInput, after elapsed: Double, at time: Double, reduced: Bool
    ) -> WidgetMotionFrame {
        let levelValue = input.isVoiceReactive ? input.levelProvider?() : nil
        return frame(
            state: input.state, levelSample: levelValue, isVoiceReactive: input.isVoiceReactive,
            after: elapsed, at: time, reduced: reduced)
    }

    mutating func frame(
        state: WidgetVisualState,
        levelSample: Float? = nil,
        isVoiceReactive: Bool = false,
        after elapsed: Double,
        at time: Double,
        reduced: Bool
    ) -> WidgetMotionFrame {
        let restarts = restarts
        let voiced = isVoiceReactive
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
        let target = level(for: state, levelSample: levelSample, reduced: reduced)
        let heard = voiced ? signal.level + Float(hearing) * (target - signal.level) : target
        let follow = softensFluidSpeech && voiced ? Self.fluidSpeechFollow(for: finish) : .standard
        signal.follow(heard, voiced: voiced, elapsed: restarts ? 1 : motionElapsed, follow: follow)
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
        let goal = theme.motionColors.color(for: state, style: style)
        let toneGoal = theme.inkPalette.tone(for: state, style: style)
        guard let tintGoal else {
            setStateColors(for: state)
            return
        }
        if goal != tintGoal || (finish == .ink && toneGoal != inkToneGoal) {
            tintFromState = tintGoalState
            tintGoalState = state
            tintStart = tint
            self.tintGoal = goal
            inkToneStart = inkTone
            inkToneGoal = toneGoal
            tintElapsed = 0
        }
        let tintDone = tint == goal
        let toneDone = finish != .ink || inkTone == toneGoal
        guard !tintDone || !toneDone else { return }
        tintElapsed += state == .cancelled ? min(elapsed, 2 * Self.firstStep) : elapsed
        let duration = state == .cancelled ? Self.cancellationTintDuration : Self.tintDuration
        let progress = min(1, tintElapsed / duration)
        let eased = progress * progress * (3 - 2 * progress)
        if progress == 1 {
            tint = goal
            if finish == .ink { inkTone = toneGoal }
            tintFromState = state
        } else {
            tint = tintStart.mixed(toward: goal, fraction: eased)
            if finish == .ink { inkTone = inkToneStart.mixed(toward: toneGoal, fraction: eased) }
        }
    }

    private func level(for state: WidgetVisualState, levelSample: Float?, reduced: Bool) -> Float {
        switch state {
        case .speaking: min(1, max(0, levelSample ?? 0))
        case .recording, .listening:
            WidgetVoiceSignal.normalizedMicrophone(levelSample ?? AudioLevelMath.unmeteredPeakLevel)
        case .startingSlowly: reduced ? 0.27 : Float(0.27 + 0.13 * cos(6.4 * breath))
        case .idle, .starting: Float(Self.idleLevel + (reduced ? 0 : Self.idleDrift * sin(1.1 * breath)))
        case .paused: 0.095
        case .cancelled: Float(0.08 + 0.46 * shudder.strength * (0.8 + 0.2 * sin(42 * shudder.age)))
        case .processing, .processingStalled: 0
        }
    }
}
