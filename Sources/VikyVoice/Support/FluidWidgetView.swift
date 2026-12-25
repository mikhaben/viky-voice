import AppKit
import Metal

final class FluidWidgetView: WidgetMotionView {
    init(frame: NSRect, renderers: WidgetRendererCache = .shared, theme: WidgetTheme) {
        super.init(frame: frame, motion: FluidMotion(), renderers: renderers, theme: theme)
    }

    convenience init(frame: NSRect, renderers: WidgetRendererCache = .shared, finish: WidgetFinish = .glow) {
        self.init(frame: frame, renderers: renderers, theme: WidgetTheme.forFinish(finish))
    }
}

final class FluidMotion: WidgetMotion {
    struct State: Sendable {
        let uniforms: WidgetUniforms
        let surface: [SIMD4<Float>]
        let x: SIMD4<Double>
        let y: SIMD4<Double>
        let velocityX: SIMD4<Double>
        let velocityY: SIMD4<Double>
        let previousPower: SIMD4<Double>
        let previousEnergy: Double
        let flow: Double
    }

    static let largestRadius = 19.4
    private static let amplitude = SIMD4(1.67, 0.72, 0.59, 0.31)
    private static let frequency = SIMD4<Double>(14, 22, 32, 44)
    private static let rate = SIMD4(1, -1.32, 1.85, -2.13)
    private static let angle = SIMD4(0, 2.1, -0.6, -2)

    let shader = WidgetShader.fluid
    let style = WidgetStyle.fluid
    let canvas = CGSize(width: 46, height: 44)
    private(set) var uniforms = WidgetUniforms()
    private(set) var surface = [SIMD4<Float>](repeating: .zero, count: 4)
    private var x = SIMD4<Double>.zero
    private var y = SIMD4<Double>.zero
    private var velocityX = SIMD4<Double>.zero
    private var velocityY = SIMD4<Double>.zero
    private var previousPower = SIMD4<Double>.zero
    private var previousEnergy = 0.0
    private var flow = 0.7

    private static func baseRadius(energy: Double) -> Double { 12.35 + 5.3 * energy }

    func advance(_ frame: WidgetMotionFrame) {
        var energy = WidgetMotionMath.mix(frame.level, 0.54 + 0.09 * sin(flow * 1.53), frame.work)
        if frame.reduced {
            flow = 0.7
            energy = WidgetMotionMath.mix(0.24 + 0.3 * frame.level, 0.4, frame.work)
            x = .zero
            y = .zero
            velocityX = .zero
            velocityY = .zero
            previousPower = .zero
            surface = [SIMD4<Float>](repeating: .zero, count: 4)
        } else {
            deform(frame, energy: energy)
        }
        previousEnergy = energy
        uniforms.motion = SIMD4(Float(flow), Float(energy), 0, 0)
        uniforms.tint = frame.tint.uniform()
        uniforms.detail = SIMD4(Float(frame.shudder.strength), Float(frame.shudder.age), 0, 0)
    }

    private func deform(_ frame: WidgetMotionFrame, energy: Double) {
        let drift = WidgetMotionMath.mix(0.36, 0.21, frame.ambient)
        let speed = WidgetMotionMath.mix(drift + energy * 2.9, 2.45, frame.work)
        flow += frame.elapsed * frame.tempo * speed * frame.facing
        let steps = max(1, Int((frame.elapsed * 180).rounded(.up)))
        let step = frame.reactionElapsed / Double(steps)
        var excursion = 0.0
        for mode in 0..<4 {
            var sum = 0.0
            for band in (4 * mode)..<(4 * mode + 4) { sum += frame.bands[band] * frame.bands[band] }
            let power = (sum * 0.25).squareRoot() * (1 - frame.work)
            let axis = Self.rate[mode] * flow + Self.angle[mode] + power * 1.4
            let across = cos(axis)
            let along = sin(axis)
            let amplitude = Self.amplitude[mode]
            let frequency = Self.frequency[mode]
            let force = amplitude * (0.76 * energy + 0.6 * power)
            if frame.restarts {
                x[mode] = across * force
                y[mode] = along * force
                velocityX[mode] = 0
                velocityY[mode] = 0
            } else if frame.elapsed > 0 {
                let kick =
                    amplitude * frequency
                    * (0.84 * (energy - previousEnergy) + 0.94 * (power - previousPower[mode]))
                velocityX[mode] += kick * (across - 0.46 * along)
                velocityY[mode] += kick * (along + 0.46 * across)
                let damping = 0.42 * frequency + 4
                for _ in 0..<steps {
                    let pullX =
                        (force * across - x[mode]) * frequency * frequency - damping * velocityX[mode]
                        - 6 * velocityY[mode]
                    let pullY =
                        (force * along - y[mode]) * frequency * frequency - damping * velocityY[mode]
                        + 6 * velocityX[mode]
                    velocityX[mode] += pullX * step
                    velocityY[mode] += pullY * step
                    x[mode] += velocityX[mode] * step
                    y[mode] += velocityY[mode] * step
                }
            }
            previousPower[mode] = power
            excursion += (x[mode] * x[mode] + y[mode] * y[mode]).squareRoot()
        }
        let base = Self.baseRadius(energy: energy)
        let room = min(3.45, Self.largestRadius - base * (1 + 0.05 * frame.shudder.strength))
        let scale = room / max(room, excursion)
        surface[0] = SIMD4<Float>(x * scale)
        surface[1] = SIMD4<Float>(y * scale)
        surface[2] = SIMD4<Float>(velocityX / Self.frequency * scale)
        surface[3] = SIMD4<Float>(velocityY / Self.frequency * scale)
    }

    func draw(with encoder: any MTLRenderCommandEncoder) {
        encoder.setFragmentBytes(surface, length: MemoryLayout<SIMD4<Float>>.stride * surface.count, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    func radius(at angle: Double) -> Double {
        let base = Self.baseRadius(energy: Double(uniforms.motion.y))
        let (strength, age) = (Double(uniforms.detail.x), Double(uniforms.detail.y))
        let ripple = strength * base * (0.05 * sin(9 * angle + 40 * age) - 0.02 * (1 + sin(6 * age)))
        return (0..<4).reduce(base + ripple) { radius, mode in
            let turn = Double(mode + 2) * angle
            return radius + Double(surface[0][mode]) * cos(turn) + Double(surface[1][mode]) * sin(turn)
        }
    }

    var silhouette: CGPath { WidgetSilhouette.closed(radius: radius(at:)) }

    func snapshot() -> WidgetMotionSnapshot {
        .fluid(
            State(
                uniforms: uniforms, surface: surface, x: x, y: y, velocityX: velocityX,
                velocityY: velocityY, previousPower: previousPower, previousEnergy: previousEnergy, flow: flow))
    }

    func restore(from snapshot: WidgetMotionSnapshot) {
        guard case .fluid(let state) = snapshot else { return }
        uniforms = state.uniforms
        surface = state.surface
        x = state.x
        y = state.y
        velocityX = state.velocityX
        velocityY = state.velocityY
        previousPower = state.previousPower
        previousEnergy = state.previousEnergy
        flow = state.flow
    }
}

enum WidgetSilhouette {
    static func closed(radius: (Double) -> Double) -> CGPath {
        let path = CGMutablePath()
        path.addLines(
            between: (0..<64).map { index in
                let angle = Double(index) / 64 * 2 * .pi
                return CGPoint(x: radius(angle) * cos(angle), y: radius(angle) * sin(angle))
            })
        path.closeSubpath()
        return path
    }
}
