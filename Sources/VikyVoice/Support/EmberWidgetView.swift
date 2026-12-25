import AppKit
import Metal

final class EmberWidgetView: WidgetMotionView {
    init(frame: NSRect, renderers: WidgetRendererCache = .shared, theme: WidgetTheme) {
        super.init(frame: frame, motion: EmberMotion(), renderers: renderers, theme: theme)
    }

    convenience init(frame: NSRect, renderers: WidgetRendererCache = .shared, finish: WidgetFinish = .glow) {
        self.init(frame: frame, renderers: renderers, theme: WidgetTheme.forFinish(finish))
    }
}

final class EmberMotion: WidgetMotion {
    private static let count = 128
    private static let directions = [-2.27, 1.94, 0.27, -0.98]

    private struct Bearing {
        let cosine: Double
        let sine: Double

        init(_ angle: Double) {
            cosine = cos(angle)
            sine = sin(angle)
        }

        func cosine(minus other: Bearing) -> Double { cosine * other.cosine + sine * other.sine }
        func sine(minus other: Bearing) -> Double { sine * other.cosine - cosine * other.sine }
        func sine(plus other: Bearing) -> Double { sine * other.cosine + cosine * other.sine }
    }

    private struct Harmonics {
        let once: Bearing
        let twice: Bearing
        let triple: Bearing
        let fivefold: Bearing
        let sixfold: Bearing

        init(_ angle: Double) {
            once = Bearing(angle)
            twice = Bearing(2 * angle)
            triple = Bearing(3 * angle)
            fivefold = Bearing(5 * angle)
            sixfold = Bearing(6 * angle)
        }
    }

    struct Particle: Sendable {
        var displacement = 0.0
        var velocity = 0.0
        var drive = 0.0
        var thickness = 0.0
        var transport = 0.0
        var pool = 0.0
    }

    struct Jet: Sendable {
        var strength = 0.0
        var angle = 0.0
        var power = 0.0
    }

    struct State: Sendable {
        let uniforms: WidgetUniforms
        let skin: [SIMD4<Float>]
        let particles: [Particle]
        let jets: [Jet]
        let energy: Double
        let flow: Double
        let impulse: Double
    }

    let shader = WidgetShader.ember
    let style = WidgetStyle.ember
    let canvas = CGSize(width: 46, height: 46)
    let fit: CGFloat = 0.82
    private(set) var uniforms = WidgetUniforms()
    private(set) var skin = [SIMD4<Float>](repeating: .zero, count: count)
    private static let harmonics = (0..<count).map { Harmonics(Double($0) * 2 * .pi / Double(count)) }
    private var particles = [Particle](repeating: Particle(), count: count)
    private var jets = [Jet](repeating: Jet(), count: 4)
    private var energy = 0.0
    private var flow = 0.7
    private var impulse = 0.0

    func advance(_ frame: WidgetMotionFrame) {
        let steady = WidgetMotionMath.mix(0.21 + 0.29 * frame.level, 0.42, frame.work)
        let live = WidgetMotionMath.mix(frame.level, 0.54 + 0.12 * sin(1.62 * flow), frame.work)
        excite(frame, energy: frame.reduced ? steady : live)
        if frame.elapsed > 0, !frame.reduced, !frame.restarts { integrate(frame.reactionElapsed) }
        shape(frame.shudder)
        uniforms.motion = SIMD4(Float(flow), Float(energy), Float(impulse), 0)
        uniforms.tint = frame.tint.uniform(heat: frame.tint.emberHeat)
    }

    private func excite(_ frame: WidgetMotionFrame, energy next: Double) {
        let settles = frame.restarts || frame.reduced
        let attack = settles ? 0 : next - energy
        impulse = settles ? 0 : tanh(impulse * exp(-frame.elapsed * 11) + 1.55 * attack)
        energy = next
        if frame.reduced {
            flow = 0.7
        } else {
            let speed = WidgetMotionMath.mix(0.82 + 3.45 * energy, 2.85, frame.work)
            flow += frame.elapsed * frame.tempo * speed * frame.facing
        }
        var shift = 0.0
        for index in jets.indices {
            let heard = frame.bands[(4 * index)..<(4 * index + 4)]
            let peak = heard.max() ?? 0
            let sum = heard.reduce(0) { $0 + $1 * $1 }
            let working = 0.31 + 0.23 * cos(flow * 1.5 - 2.1 * Double(index))
            let power = WidgetMotionMath.mix(0.68 * peak + 0.16 * sum.squareRoot(), working, frame.work)
            let flux = settles ? 0 : power - jets[index].power
            jets[index].power = power
            shift += (Double(index) - 1.5) * power
            let wave = 0.5 + 0.5 * cos(1.48 * flow + Double(index) * 2.35 + 0.7 * sin(flow * 0.83 - Double(index)))
            jets[index].strength =
                frame.reduced
                ? 0.14 + 0.1 * energy
                : max(
                    0,
                    0.04 + energy * (0.13 + 0.27 * wave) + power * (0.53 + 0.53 * wave) + 0.48 * flux
                        + 0.26 * attack)
            jets[index].angle =
                Self.directions[index] + 0.43 * flow + 0.16 * sin(flow * 1.06 + Double(index) * 2.19) + 0.11 * power
        }
        push(attack: attack, shift: shift, settles: settles)
    }

    private func push(attack: Double, shift: Double, settles: Bool) {
        let energy = energy
        let twist = Bearing(flow * 0.68 + 0.17 * shift + 0.26 * impulse)
        let bending = Bearing(0.83 * flow + 0.23 * shift)
        let rippling = Bearing(flow * 1.12 + 0.64 * jets[3].power)
        let drifting = Bearing(flow)
        let sinking = -flow * 0.86
        let reaches = jets.enumerated().map { index, jet in
            (bearing: Bearing(jet.angle), strength: jet.strength, focus: 5.5 + 1.25 * Double(index))
        }
        let middle = jets[2].power
        for index in particles.indices {
            let here = Self.harmonics[index]
            var particle = particles[index]
            let stretch = here.twice.cosine(minus: twist)
            let bend = here.triple.sine(plus: bending)
            var push = 0.0
            var torque = 0.0
            for jet in reaches {
                let reach = jet.strength * exp((here.once.cosine(minus: jet.bearing) - 1) * jet.focus)
                push += reach
                torque += here.once.sine(minus: jet.bearing) * reach
            }
            let ripple = here.sixfold.sine(plus: rippling)
            let drive =
                (0.44 + 0.98 * energy) * stretch + (0.32 + 0.78 * energy) * bend
                + (0.15 + 0.34 * energy) * ripple + 1.85 * (push - 0.42 * energy)
            let pool =
                0.78 * here.once.cosine(minus: twist)
                + 0.5 * here.triple.sine(plus: Bearing(sinking + 0.54 * here.twice.sine(plus: drifting)))
                + 0.26 * middle * here.fivefold.sine(plus: drifting) + 2.6 * torque
            particle.drive = drive
            particle.pool = pool
            if settles {
                particle.displacement = drive
                particle.thickness = pool
                particle.velocity = 0
                particle.transport = 0
            } else {
                particle.velocity += attack * (27 * stretch + 19 * bend + 37 * push)
                particle.transport += attack * (19 * here.once.sine(minus: twist) + 56 * torque)
            }
            particles[index] = particle
        }
    }

    private func integrate(_ elapsed: Double) {
        let steps = Int((elapsed * 240).rounded(.up))
        let step = elapsed / Double(steps)
        particles.withUnsafeMutableBufferPointer { ring in
            for _ in 0..<steps {
                for index in 0..<Self.count {
                    let before = ring[(index + 127) & 127]
                    let after = ring[(index + 1) & 127]
                    let here = ring[index]
                    let curvature = before.displacement + after.displacement - 2 * here.displacement
                    let diffusion = before.thickness + after.thickness - 2 * here.thickness
                    let radial =
                        335 * (here.drive - here.displacement) + 7700 * curvature - 11 * here.velocity
                    let lateral = 235 * (here.pool - here.thickness) + 4300 * diffusion - 12 * here.transport
                    ring[index].velocity += step * (radial + 112 * (before.thickness - after.thickness))
                    ring[index].transport +=
                        step * (lateral + 92 * (after.displacement - before.displacement) - 45 * here.displacement)
                }
                for index in 0..<Self.count {
                    ring[index].displacement += step * ring[index].velocity
                    ring[index].thickness += step * ring[index].transport
                }
            }
        }
    }

    private func shape(_ shudder: WidgetShudder) {
        for (index, particle) in particles.enumerated() {
            let lean = 0.73 * particle.displacement + 0.27 * particle.drive
            var radius = 13.95 + 1.65 * energy + 2.85 * tanh(lean / 2.5)
            var tube = 2.5 + 0.66 * energy + 1.04 * tanh((particle.thickness - 0.12 * lean) / 1.31)
            if shudder.strength > 0 {
                let angle = Double(index) * 2 * .pi / Double(Self.count)
                let shiver = 1.32 * sin(9 * angle - 40 * shudder.age) + 0.4 * sin(5 * angle + 58 * shudder.age) - 1.5
                radius += shudder.strength * shiver
                tube += shudder.strength * 0.52 * sin(7 * angle + 44 * shudder.age)
            }
            let stir = tanh(particle.velocity / 21)
            let swirl = tanh(0.56 * particle.thickness + particle.transport / 15)
            skin[index] = SIMD4(Float(radius), Float(tube), Float(stir), Float(swirl))
        }
    }

    func draw(with encoder: any MTLRenderCommandEncoder) {
        encoder.setFragmentBytes(skin, length: MemoryLayout<SIMD4<Float>>.stride * skin.count, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    var silhouette: CGPath {
        let path = CGMutablePath()
        for side in [1.0, -1.0] {
            path.addPath(
                WidgetSilhouette.closed { angle in
                    let edge = skin[Int((angle / (2 * .pi) * 128).rounded()) & 127]
                    return Double(edge.x) + side * Double(edge.y)
                })
        }
        return path
    }

    func snapshot() -> WidgetMotionSnapshot {
        .ember(
            State(
                uniforms: uniforms, skin: skin, particles: particles, jets: jets,
                energy: energy, flow: flow, impulse: impulse))
    }

    func restore(from snapshot: WidgetMotionSnapshot) {
        guard case .ember(let state) = snapshot else { return }
        uniforms = state.uniforms
        skin = state.skin
        particles = state.particles
        jets = state.jets
        energy = state.energy
        flow = state.flow
        impulse = state.impulse
    }
}
