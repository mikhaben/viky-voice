import CoreGraphics
import Foundation
import Metal

protocol WidgetMotion: AnyObject {
    var shader: WidgetShader { get }
    var style: WidgetStyle { get }
    var canvas: CGSize { get }
    var fit: CGFloat { get }
    var uniforms: WidgetUniforms { get }
    var silhouette: CGPath { get }
    func advance(_ frame: WidgetMotionFrame)
    func draw(with encoder: any MTLRenderCommandEncoder)
    func draw(with encoder: any MTLRenderCommandEncoder, uniforms: WidgetUniforms, renderer: WidgetRenderer)
    func snapshot() -> WidgetMotionSnapshot
    func restore(from snapshot: WidgetMotionSnapshot)
}

extension WidgetMotion {
    var fit: CGFloat { 1 }
    func draw(with encoder: any MTLRenderCommandEncoder, uniforms: WidgetUniforms, renderer: WidgetRenderer) {
        draw(with: encoder)
    }
}

struct WidgetMotionFrame: Sendable {
    var elapsed: Double
    var tempo: Double
    var level: Double
    var bands: [Double]
    var work: Double
    var ambient: Double
    var shudder: WidgetShudder
    var facing: Double
    var tint: StateColor
    var restarts: Bool
    var reduced: Bool

    var reactionElapsed: Double { elapsed * 1.25 }
}

struct WidgetGlide: Sendable {
    private(set) var value: Double
    private var velocity = 0.0

    init(_ value: Double) { self.value = value }

    mutating func jump(to target: Double) { self = WidgetGlide(target) }

    mutating func follow(_ target: Double, rate: Double, elapsed: Double) {
        let offset = value - target
        let pull = (velocity + rate * offset) * elapsed
        let decay = exp(-rate * elapsed)
        value = target + (offset + pull) * decay
        velocity = (velocity - rate * pull) * decay
    }
}

struct WidgetShudder: Sendable {
    static let duration = 0.7
    static let none = WidgetShudder(age: duration, grip: 0)

    let age: Double
    let strength: Double
    let presence: Double

    init(age: Double, grip: Double) {
        self.age = max(0, age)
        let progress = min(1, self.age / Self.duration)
        let flash = self.age < 0.055 ? 1 : (1 - progress) * (0.45 + 0.55 * abs(sin(self.age * 58)))
        let force = 0.62 * (1 - progress * progress) + 0.38 * flash
        strength = grip * force
        presence = min(grip, force * 4)
    }
}

struct WidgetVoiceSignal: Sendable {
    static let bandCount = 16
    private static let risingOnset = 0.05

    struct Follow: Sendable {
        static let standard = Follow(attack: 0.014, release: 0.085)
        let attack: Float
        let release: Float
    }

    private(set) var level: Float = 0
    private(set) var isRising = false
    private(set) var bands = [Double](repeating: 0, count: bandCount)
    private var sustained: Float = 0
    private var articulation = 0.0

    static func normalizedMicrophone(_ decibels: Float) -> Float {
        AudioLevelMath.normalize(decibels, floorDB: -50, ceilingDB: -8, curve: 0.62)
    }

    static func envelope(
        current: Float, target: Float, elapsed: Double, follow: Follow = .standard
    ) -> Float {
        AudioLevelMath.follow(
            current: current, target: target, deltaTime: Float(elapsed), attack: follow.attack,
            release: follow.release)
    }

    mutating func follow(_ target: Float, voiced: Bool, elapsed: Double, follow: Follow) {
        level = Self.envelope(current: level, target: target, elapsed: elapsed, follow: follow)
        let onset = Double(max(0, level - sustained))
        isRising = voiced && onset > Self.risingOnset
        sustained = AudioLevelMath.follow(
            current: sustained, target: level, deltaTime: Float(elapsed), attack: 0.16, release: 0.16)
        guard voiced else {
            for index in bands.indices { bands[index] *= exp(-elapsed / 0.07) }
            return
        }
        articulation += elapsed * (2.2 * Double(level) + 16 * onset)
        let power = Double(level)
        let open = 5.8 + 1.6 * sin(articulation)
        let bright = 9.9 + 1.9 * sin(1.7 * articulation + 1)
        for index in bands.indices {
            let band = Double(index)
            let voice =
                0.88 * peak(band, 1.1) + peak(band, open) + 0.76 * peak(band, bright)
                + 0.53 * peak(band, bright + 1.8) + 0.12 * peak(band, 14)
            let heard = min(1, power * min(1, voice) + onset * 0.9 * peak(band, 14))
            let time = heard > bands[index] ? 0.0095 : 0.07
            bands[index] += (heard - bands[index]) * (1 - exp(-elapsed / time))
        }
    }

    private func peak(_ band: Double, _ center: Double) -> Double { exp(-(band - center) * (band - center)) }
}

enum WidgetMotionMath {
    static func bell(_ x: Double) -> Double { exp(-x * x) }
    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
}

extension StateColor {
    var emberHeat: Double { min(1, max(0, (red - max(green, blue)) / 0.9)) }

    func uniform(heat: Double = 0) -> SIMD4<Float> {
        SIMD4(Float(red), Float(green), Float(blue), Float(heat))
    }
}
