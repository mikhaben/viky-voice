import AppKit
import Metal

final class VoiceBarsWidgetView: WidgetMotionView {
    init(frame: NSRect, renderers: WidgetRendererCache = .shared, theme: WidgetTheme) {
        super.init(frame: frame, motion: VoiceBarsMotion(), renderers: renderers, theme: theme)
    }

    convenience init(frame: NSRect, renderers: WidgetRendererCache = .shared, finish: WidgetFinish = .glow) {
        self.init(frame: frame, renderers: renderers, theme: WidgetTheme.forFinish(finish))
    }
}

final class VoiceBarsMotion: WidgetMotion {
    struct Reed: Sendable {
        var height = 0.0
        var speed = 0.0
        var target = 0.0
        var echo = 0.0
    }

    struct State: Sendable {
        let uniforms: WidgetUniforms
        let instances: [SIMD4<Float>]
        let reeds: [Reed]
        let spectrum: SpectrumMotion
    }

    let shader = WidgetShader.bars
    let style = WidgetStyle.voiceBars
    let canvas = CGSize(width: 76, height: 40)
    private(set) var uniforms = WidgetUniforms()
    private(set) var instances: [SIMD4<Float>] = []
    private var reeds = [Reed](repeating: Reed(), count: 15)
    private var spectrum = SpectrumMotion()

    func advance(_ frame: WidgetMotionFrame) {
        spectrum.advance(
            frame, speed: WidgetMotionMath.mix(1.12, 0.93, frame.ambient), voiceGain: 4.65 * (1 - frame.ambient))
        let steps = max(1, Int((frame.elapsed * 240).rounded(.up)))
        let step = frame.reactionElapsed / Double(steps)
        instances.removeAll(keepingCapacity: true)
        for index in reeds.indices {
            let position = Double(index - 7)
            let x = position * 4.68
            let local = 0.72 * spectrum.bands[index] + 0.28 * spectrum.bands[index + 1]
            let listening = WidgetMotionMath.mix(
                voiceTarget(index, local: local), ambientTarget(position), frame.ambient)
            let target = WidgetMotionMath.mix(
                WidgetMotionMath.mix(listening, workTarget(position), frame.work),
                shudderTarget(position, frame.shudder), frame.shudder.presence)
            var reed = reeds[index]
            if frame.restarts || frame.reduced {
                reed = Reed(height: target, speed: 0, target: target, echo: 0)
            } else if frame.elapsed > 0 {
                let frequency = 33 + 10 * cos(position * 1.89) + 5 * local
                let damping = WidgetMotionMath.mix(1.12, 1.7, frame.work) * frequency
                reed.speed += frequency * (target - reed.target) * 0.68
                for _ in 0..<steps {
                    reed.speed += ((target - reed.height) * frequency * frequency - damping * reed.speed) * step
                    reed.height += reed.speed * step
                }
            }
            reed.target = target
            let drive = max(0, 0.64 * reed.height + 0.36 * target)
            let power = drive < 0.76 ? drive : 0.76 + 0.24 * tanh((drive - 0.76) / 0.24)
            let limit = (15.52 * 15.52 - pow(max(0, abs(x) - 18), 2)).squareRoot()
            let height = 0.36 + (limit - 0.36) * power
            reed.echo = frame.restarts || frame.reduced ? height : max(height, reed.echo - frame.elapsed * 60)
            reeds[index] = reed
            instances.append(SIMD4(Float(x), Float(height), Float(reed.echo), Float(power)))
        }
        uniforms.tint = frame.tint.uniform()
    }

    private func voiceTarget(_ index: Int, local: Double) -> Double {
        let position = Double(index - 7)
        let flow = spectrum.flow
        let neighbors = (spectrum.bands[max(0, index - 1)] + spectrum.bands[index + 1]) * 0.5
        let harmonic =
            0.77 * WidgetMotionMath.bell((position + 4.48 - 1.31 * sin(0.95 * flow + spectrum.low)) * 0.78)
            + 0.95 * WidgetMotionMath.bell((position - 1.37 * cos(flow * 1.12 - spectrum.middle)) * 0.82)
            + 0.79 * WidgetMotionMath.bell((position - 4.12 - 1.5 * sin(flow * 1.37 + spectrum.high)) * 0.85)
        let roll = 0.95 + 0.17 * cos(2.44 * position - flow) + 0.09 * sin(1.71 * position + 0.77 * flow)
        return (0.14 + 0.66 * harmonic) * pow(spectrum.level, 0.81) * roll
            + (0.61 * local + 0.14 * neighbors) * (0.44 + 0.56 * spectrum.level)
    }

    private func ambientTarget(_ position: Double) -> Double {
        0.07 + 0.16 * WidgetMotionMath.bell((position - 3.8 * sin(0.83 * spectrum.flow)) * 0.46)
            + 0.085 * WidgetMotionMath.bell((position + 4 * cos(0.67 * spectrum.flow)) * 0.55)
    }

    private func shudderTarget(_ position: Double, _ shudder: WidgetShudder) -> Double {
        let shiver = 0.28 * sin(2.9 * position + 42 * shudder.age) + 0.18 * cos(1.52 * position - 57 * shudder.age)
        return 0.1 + shudder.strength * (0.36 + shiver)
    }

    private func workTarget(_ position: Double) -> Double {
        let moving = sin(spectrum.flow * 0.87) * 4.45
        return 0.1 + 0.65 * WidgetMotionMath.bell((position - moving) * 0.49)
            + 0.18 * WidgetMotionMath.bell((position + moving) * 0.61)
    }

    func draw(with encoder: any MTLRenderCommandEncoder) {
        encoder.setVertexBytes(
            instances, length: MemoryLayout<SIMD4<Float>>.stride * instances.count, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
    }

    var silhouette: CGPath {
        let path = CGMutablePath()
        for bar in instances {
            let reach = CGFloat(bar.y) + 1.56
            path.addRoundedRect(
                in: CGRect(x: CGFloat(bar.x) - 1.56, y: -reach, width: 3.12, height: 2 * reach),
                cornerWidth: 1.56, cornerHeight: 1.56)
        }
        return path
    }

    func snapshot() -> WidgetMotionSnapshot {
        .voiceBars(State(uniforms: uniforms, instances: instances, reeds: reeds, spectrum: spectrum))
    }

    func restore(from snapshot: WidgetMotionSnapshot) {
        guard case .voiceBars(let state) = snapshot else { return }
        uniforms = state.uniforms
        instances = state.instances
        reeds = state.reeds
        spectrum = state.spectrum
    }
}
