import AppKit
import Metal

final class MatrixDotView: WidgetMotionView {
    init(frame: NSRect, renderers: WidgetRendererCache = .shared, theme: WidgetTheme) {
        super.init(frame: frame, motion: MatrixMotion(), renderers: renderers, theme: theme)
    }

    convenience init(frame: NSRect, renderers: WidgetRendererCache = .shared, finish: WidgetFinish = .glow) {
        self.init(frame: frame, renderers: renderers, theme: WidgetTheme.forFinish(finish))
    }
}

final class MatrixMotion: WidgetMotion {
    struct Cell: Sendable {
        let x: Double
        let y: Double
        let column: Double
        let row: Double
        let edge: Double
        let band: Int
        var charge = 0.0
    }

    private struct Column {
        let crest: Double
        let bed: Double
        let pivot: Double
        let ridge: Double
    }

    struct Front: Sendable {
        var age: Double
        let x: Double
        let y: Double
        let speed: Double
        let width: Double
        let power: Double
        let stretch: Double
        let slope: Double
        let side: Double
        let diagonal: Bool
        var fade = 1.0

        mutating func travel(_ elapsed: Double) {
            age += elapsed
            fade = exp(-age * 1.72)
        }

        func light(column: Double, row: Double) -> Double {
            let across = column - x
            let down = row - y
            let distance =
                diagonal
                ? side * across + slope * down + 0.06 * down * down
                : hypot(across + 0.28 * slope * down, down * stretch)
            let offset = (distance - speed * age) / width
            guard offset > -7, offset < 3.5 else { return 0 }
            return power * fade
                * (1.56 * WidgetMotionMath.bell(offset) + 0.41 * WidgetMotionMath.bell((offset + 2.75) * 0.85))
        }
    }

    let shader = WidgetShader.matrix
    let style = WidgetStyle.matrix
    let canvas = CGSize(width: 66, height: 40)
    private(set) var uniforms = WidgetUniforms()
    private(set) var instances: [SIMD4<Float>] = []
    private var cells = MatrixMotion.makeCells()
    private var fronts: [Front] = []
    private var spectrum = SpectrumMotion()
    private var seed = 0.0
    private var buildup = 0.17

    private static func makeCells() -> [Cell] {
        (-5...5).flatMap { row in
            (-9...9).compactMap { column in
                let x = Double(column) * 3.42
                let y = Double(row) * 3.53
                let clearance = 20 - hypot(max(0, abs(x) - 13), y)
                guard clearance >= 1.39 else { return nil }
                let fade = WidgetMotionMath.clamp((clearance + 0.56) / 9.37)
                return Cell(
                    x: x, y: y, column: Double(column), row: Double(row), edge: fade * fade * (3 - 2 * fade),
                    band: Int((15 * Double(column + 9) / 18).rounded()))
            }
        }
    }

    func advance(_ frame: WidgetMotionFrame) {
        spectrum.advance(
            frame, speed: WidgetMotionMath.mix(1.17, 0.93, frame.ambient), voiceGain: 3.8 * (1 - frame.ambient))
        advanceFronts(frame)
        let afterglow = exp(-frame.elapsed * 17)
        instances.removeAll(keepingCapacity: true)
        let columns = (-9...9).map { column(Double($0)) }
        for index in cells.indices {
            var cell = cells[index]
            let column = columns[Int(cell.column) + 9]
            let voice = WidgetMotionMath.mix(
                voiceSignal(cell, column), ambientSignal(cell, column), frame.ambient)
            let signal = WidgetMotionMath.mix(
                WidgetMotionMath.mix(voice, workSignal(cell, column), frame.work),
                shudderSignal(cell, frame.shudder), frame.shudder.presence)
            let glow = cell.charge * afterglow * (1 - frame.shudder.presence)
            cell.charge = frame.reduced || frame.restarts ? signal : max(signal, glow)
            cells[index] = cell
            let light = WidgetMotionMath.clamp(1 - exp(-1.85 * cell.charge))
            instances.append(SIMD4(Float(cell.x), Float(cell.y), Float(light), Float(cell.edge)))
        }
        uniforms.tint = frame.tint.uniform()
    }

    private func column(_ column: Double) -> Column {
        let flow = spectrum.flow
        return Column(
            crest: 1.63 * sin(0.55 * column - flow) + 0.62 * cos(0.92 * column + 0.62 * flow),
            bed: 0.34 * (1 - spectrum.level) * (0.8 + 0.2 * cos(0.48 * column)),
            pivot: 2.76 * sin(0.38 * column - flow),
            ridge: 1.48 * sin(0.43 * column - flow) + 0.62 * cos(0.53 * column + 0.82 * flow))
    }

    private func voiceSignal(_ cell: Cell, _ column: Column) -> Double {
        let level = spectrum.level
        let local = spectrum.bands[cell.band]
        let bed = column.bed * WidgetMotionMath.bell(cell.row * 1.38)
        let power = 0.45 * level + 0.52 * local
        let ribbon = WidgetMotionMath.bell((cell.row - column.crest * level) / (1.09 + 0.44 * local))
        var signal = bed + power * (0.17 + 0.66 * ribbon)
        for front in fronts { signal += front.light(column: cell.column, row: cell.row) }
        return signal
    }

    private func ambientSignal(_ cell: Cell, _ column: Column) -> Double {
        0.04 + 0.38 * WidgetMotionMath.bell((cell.row - column.ridge) * 0.69)
            + 0.15 * WidgetMotionMath.bell((cell.row + column.ridge) * 0.94)
    }

    private func shudderSignal(_ cell: Cell, _ shudder: WidgetShudder) -> Double {
        let scatter = 0.55 * sin(3 * cell.column - 2 * cell.row)
        let crest = 0.5 + 0.5 * cos(1.62 * hypot(cell.column, 1.3 * cell.row) - 49 * shudder.age + scatter)
        return 0.1 + (0.22 + 1.6 * crest * crest * crest) * shudder.strength
    }

    private func workSignal(_ cell: Cell, _ column: Column) -> Double {
        0.84 * WidgetMotionMath.bell((cell.row - column.pivot) * 1.2)
            + 0.46 * WidgetMotionMath.bell((cell.row + column.pivot) * 1.28)
    }

    private func advanceFronts(_ frame: WidgetMotionFrame) {
        if frame.restarts || frame.reduced {
            fronts.removeAll()
            buildup = 0.17
            return
        }
        for index in fronts.indices { fronts[index].travel(frame.reactionElapsed) }
        fronts.removeAll { $0.age > 0.87 }
        guard max(frame.work, frame.ambient, frame.shudder.presence) < 0.5, frame.elapsed > 0 else { return }
        let level = spectrum.level
        let middle = spectrum.middle
        let high = spectrum.high
        buildup += frame.reactionElapsed * (0.26 * level + 1.84 * pow(level, 1.4) + middle + 0.44 * high)
        let gap = fronts.last?.age ?? 10
        guard level > 0.055, (gap > 0.1 && spectrum.attack > 0.21) || buildup > 0.77 else { return }
        seed += 2.39996 + (middle - high) * 1.36
        let diagonal = cos(seed * 1.72 + spectrum.low) > 0.12
        let side: Double = sin(seed) < 0 ? -1 : 1
        fronts.append(
            Front(
                age: 0,
                x: diagonal ? -side * 8.8 : sin(seed + 2.73 * high) * 4.65,
                y: 1.97 * cos(seed - 1.9 * spectrum.low),
                speed: 17 + 10 * level + 8 * high + (diagonal ? 6 : 0),
                width: 0.68 + 0.48 * spectrum.low + 0.2 * cos(seed),
                power: min(1.25, 0.26 + 0.84 * level + 0.48 * spectrum.attack),
                stretch: 0.89 + 0.4 * middle,
                slope: (0.36 + 0.42 * high + 0.12 * cos(seed)) * (cos(seed) > 0 ? 1 : -1),
                side: side, diagonal: diagonal))
        buildup = 0
    }

    func draw(with encoder: any MTLRenderCommandEncoder) {
        encoder.setVertexBytes(
            instances, length: MemoryLayout<SIMD4<Float>>.stride * instances.count, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
    }

    struct State: Sendable {
        let uniforms: WidgetUniforms
        let instances: [SIMD4<Float>]
        let cells: [Cell]
        let fronts: [Front]
        let spectrum: SpectrumMotion
        let seed: Double
        let buildup: Double
    }

    var silhouette: CGPath {
        let path = CGMutablePath()
        for cell in instances {
            let radius = CGFloat(cell.w) * (0.6 + 0.8 * CGFloat(cell.z))
            path.addEllipse(
                in: CGRect(x: CGFloat(cell.x), y: CGFloat(cell.y), width: 0, height: 0)
                    .insetBy(dx: -radius, dy: -radius))
        }
        return path
    }

    func snapshot() -> WidgetMotionSnapshot {
        .matrix(
            State(
                uniforms: uniforms, instances: instances, cells: cells, fronts: fronts,
                spectrum: spectrum, seed: seed, buildup: buildup))
    }

    func restore(from snapshot: WidgetMotionSnapshot) {
        guard case .matrix(let state) = snapshot else { return }
        uniforms = state.uniforms
        instances = state.instances
        cells = state.cells
        fronts = state.fronts
        spectrum = state.spectrum
        seed = state.seed
        buildup = state.buildup
    }
}
