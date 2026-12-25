import AppKit
import Metal

final class VoiceWaveWidgetView: WidgetMotionView {
    init(frame: NSRect, renderers: WidgetRendererCache = .shared, theme: WidgetTheme) {
        super.init(frame: frame, motion: VoiceWaveMotion(), renderers: renderers, theme: theme)
    }

    convenience init(frame: NSRect, renderers: WidgetRendererCache = .shared, finish: WidgetFinish = .glow) {
        self.init(frame: frame, renderers: renderers, theme: WidgetTheme.forFinish(finish))
    }
}

final class VoiceWaveMotion: WidgetMotion {
    private static let pointCount = 125

    struct Sample: Sendable {
        var age: Double
        let power: Double
        let accent: Double
    }

    struct State: Sendable {
        let uniforms: WidgetUniforms
        let points: [SIMD4<Float>]
        let spectrum: SpectrumMotion
        let history: [Sample]
    }

    private static let strokes: [SIMD4<Float>] = (0..<3).flatMap { bank in
        (-2...2).flatMap { thread -> [SIMD4<Float>] in
            let filament = SIMD4(Float(bank), Float(thread), thread == 1 ? 0.84 : 0.43, thread == 1 ? 0.66 : 0.27)
            return thread == 0 ? [SIMD4(Float(bank), 0, 9.2, 0.325), filament] : [filament]
        }
    }

    private static let creases: [[SIMD4<Float>]] = (0..<3).map { bank in
        [
            SIMD4(Float(bank), -1, 0.43, 0.6),
            SIMD4(Float(bank), 0, 0.43, 0.6),
            SIMD4(Float(bank), 1, 0.62, 0.8),
        ]
    }

    private static let positions = (0..<pointCount).map { index in
        let x = 2 * Double(index) / Double(pointCount - 1) - 1
        let edge = max(0, 1 - x * x)
        return (x: x, taper: pow(edge, 0.62), edge: edge)
    }

    let shader = WidgetShader.wave
    let style = WidgetStyle.voiceWave
    let canvas = CGSize(width: 82, height: 40)
    private(set) var uniforms = WidgetUniforms()
    private var points = [SIMD4<Float>](repeating: .zero, count: pointCount)
    private var spectrum = SpectrumMotion()
    private var history: [Sample] = []

    func advance(_ frame: WidgetMotionFrame) {
        spectrum.advance(
            frame, speed: WidgetMotionMath.mix(1.14, 0.93, frame.ambient), voiceGain: 3.2 * (1 - frame.ambient))
        remember(frame)
        var cursor = 0
        for step in points.indices {
            let index = frame.facing < 0 ? points.count - 1 - step : step
            let (x, taper, edge) = Self.positions[index]
            let delay = 0.16 * (1 + frame.facing * x)
            while cursor + 1 < history.count, history[cursor + 1].age < delay { cursor += 1 }
            let newer = history[cursor]
            let older = history[min(cursor + 1, history.count - 1)]
            let gap = older.age - newer.age
            let fraction = gap > 0 ? WidgetMotionMath.clamp((delay - newer.age) / gap) : 0
            let past = WidgetMotionMath.mix(newer.power, older.power, fraction)
            let impulse = WidgetMotionMath.mix(newer.accent, older.accent, fraction)
            let spoken = pow(0.39 * spectrum.level + 0.61 * past, 0.79)
            let reach = WidgetMotionMath.mix(5.8 + (7.7 * spoken + 1.4 * impulse) * (2.0 / 3), 8.8, frame.work)
            points[index] = SIMD4(Float(x), Float(taper), Float(reach), Float(11.6 * edge * frame.shudder.strength))
        }
        uniforms.motion = SIMD4(
            Float(spectrum.flow), Float(spectrum.level), Float(frame.shudder.age), Float(frame.shudder.strength))
        uniforms.tint = frame.tint.uniform()
        uniforms.detail = SIMD4(Float(frame.facing), 0, 0, Float(Self.pointCount))
    }

    private func remember(_ frame: WidgetMotionFrame) {
        if frame.restarts || frame.reduced { history.removeAll(keepingCapacity: true) }
        guard frame.elapsed > 0 || history.isEmpty else { return }
        for index in history.indices { history[index].age += frame.elapsed }
        history.insert(Sample(age: 0, power: spectrum.level, accent: spectrum.attack), at: 0)
        while history.count > 2, history[history.count - 2].age > 0.34 { history.removeLast() }
    }

    func draw(with encoder: any MTLRenderCommandEncoder) {
        encoder.setVertexBytes(points, length: MemoryLayout<SIMD4<Float>>.stride * points.count, index: 1)
        encoder.setVertexBytes(
            Self.strokes, length: MemoryLayout<SIMD4<Float>>.stride * Self.strokes.count, index: 2)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 2 * points.count, instanceCount: Self.strokes.count)
    }

    func draw(with encoder: any MTLRenderCommandEncoder, uniforms: WidgetUniforms, renderer: WidgetRenderer) {
        guard renderer.finish == .ink, let ribbon = renderer.companionPipeline else {
            draw(with: encoder)
            return
        }
        encoder.setVertexBytes(points, length: MemoryLayout<SIMD4<Float>>.stride * points.count, index: 1)
        var passUniforms = uniforms
        let uniformStride = MemoryLayout<WidgetUniforms>.stride
        let creaseStride = MemoryLayout<SIMD4<Float>>.stride * 3
        for bank in 0..<3 {
            passUniforms.detail.y = Float(bank)
            encoder.setRenderPipelineState(ribbon)
            for shadow: Float in [1, 0] {
                passUniforms.detail.z = shadow
                encoder.setVertexBytes(&passUniforms, length: uniformStride, index: 0)
                encoder.setFragmentBytes(&passUniforms, length: uniformStride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * points.count)
            }
            encoder.setRenderPipelineState(renderer.pipeline)
            encoder.setVertexBytes(Self.creases[bank], length: creaseStride, index: 2)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 2 * points.count, instanceCount: 3)
        }
    }

    var silhouette: CGPath {
        let roll = Double(uniforms.motion.x) * 0.73 + 2.09
        let facing = Double(uniforms.detail.x)
        let shudder = Double(uniforms.motion.w)
        let centers = points.map { point in
            let x = Double(point.x)
            let carrier = 3.3 * x
            let crest = sin(carrier) * cos(roll) * facing - cos(carrier) * sin(roll)
            let quill = asin(sin(39 * x + 0.83 + 41 * Double(uniforms.motion.z))) * 2 / .pi
            let height = Double(point.y * point.z) * crest * (1 - 0.68 * shudder) + Double(point.w) * quill
            return CGPoint(x: x * 38, y: min(15, max(-15, height)))
        }
        let upper = centers.map { CGPoint(x: $0.x, y: $0.y - 0.5) }
        let lower = centers.reversed().map { CGPoint(x: $0.x, y: $0.y + 0.5) }
        let path = CGMutablePath()
        path.addLines(between: upper + lower)
        path.closeSubpath()
        return path
    }

    func snapshot() -> WidgetMotionSnapshot {
        .voiceWave(State(uniforms: uniforms, points: points, spectrum: spectrum, history: history))
    }

    func restore(from snapshot: WidgetMotionSnapshot) {
        guard case .voiceWave(let state) = snapshot else { return }
        uniforms = state.uniforms
        points = state.points
        spectrum = state.spectrum
        history = state.history
    }
}
