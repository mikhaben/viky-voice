import Foundation

struct SampleVoice {
    static let silence = AudioLevelMath.unmeteredPeakLevel
    private static let loudest: Float = -11
    private static let breathGain: Float = 0.055
    private static let longestCatchUp = 0.25

    private struct Syllable {
        var gain: Float = 0
        var breath = 0.0
        var duration = 0.0
        var isRest = false
    }

    private var generator = SeededGenerator()
    private var syllable = Syllable()
    private var elapsed = 0.0
    private var remaining = 0
    private var length = 0
    private var previous: TimeInterval?

    mutating func decibels(at time: TimeInterval) -> Float {
        elapsed += min(Self.longestCatchUp, max(0, time - (previous ?? time)))
        previous = time
        while elapsed >= syllable.duration {
            elapsed -= syllable.duration
            syllable = nextSyllable()
        }
        guard !syllable.isRest else { return Self.silence }
        let voiced = elapsed - syllable.breath
        guard voiced >= 0 else { return Self.level(Self.breathGain) }
        let shape = min(1, voiced / 0.016) * min(1, (syllable.duration - elapsed) / 0.064)
        return Self.level(syllable.gain * Float(shape))
    }

    private static func level(_ gain: Float) -> Float { max(silence, loudest + 20 * log10(max(gain, 1e-7))) }

    private mutating func nextSyllable() -> Syllable {
        if length > 0, remaining == 0 {
            length = 0
            return Syllable(duration: .random(in: 0.35...0.8, using: &generator), isRest: true)
        }
        if length == 0 {
            length = .random(in: 6...12, using: &generator)
            remaining = length
        }
        let progress = 1 - Float(remaining) / Float(length)
        remaining -= 1
        let stress = Float.random(in: 0.32...1, using: &generator)
        let breath =
            Double.random(in: 0...1, using: &generator) < 0.58 ? Double.random(in: 0.045...0.1, using: &generator) : 0
        return Syllable(
            gain: stress * (1 - 0.28 * progress), breath: breath,
            duration: breath + .random(in: 0.1...0.25, using: &generator))
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64 = 0x5649_4B59

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
