import Foundation

struct SpectrumMotion: Sendable {
    private(set) var flow = 0.7
    private(set) var level = 0.0
    private(set) var attack = 0.0
    private(set) var bands = [Double](repeating: 0, count: WidgetVoiceSignal.bandCount)
    private(set) var low = 0.0
    private(set) var middle = 0.0
    private(set) var high = 0.0

    mutating func advance(_ frame: WidgetMotionFrame, speed: Double, voiceGain: Double) {
        let input = frame.level * (1 - frame.work)
        let gain = (1 - frame.work) * (frame.reduced ? 0.35 : 1)
        var flux = 0.0
        for index in bands.indices {
            let value = frame.bands[index] * gain
            flux += pow(max(0, value - bands[index]), 2)
            bands[index] = value
        }
        low = strength(0..<5)
        middle = strength(5..<11)
        high = strength(11..<16)
        let rise = 0.89 * max(0, input - level) + 0.35 * flux.squareRoot()
        attack =
            frame.reduced || frame.restarts
            ? 0 : WidgetMotionMath.clamp(attack * exp(-frame.elapsed * 15) + rise) * (1 - frame.work)
        level = frame.reduced ? 0.16 + 0.34 * input : input
        if frame.reduced {
            flow = 0.7
        } else {
            let voice = speed + voiceGain * input + 1.6 * attack
            flow += frame.elapsed * frame.tempo * WidgetMotionMath.mix(voice, 2.45, frame.work)
        }
    }

    private func strength(_ range: Range<Int>) -> Double {
        (bands[range].reduce(0) { $0 + $1 * $1 } / Double(range.count)).squareRoot()
    }
}
