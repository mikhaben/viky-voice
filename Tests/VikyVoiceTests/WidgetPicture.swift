import AppKit
import IOSurface
import Metal
import Testing

@testable import VikyVoice

@MainActor
extension WidgetMotionView {
    var picture: IOSurface? { layer?.sublayers?.lazy.compactMap { $0.contents as? IOSurface }.first }

    var fallbackFill: CGColor? {
        layer?.sublayers?.lazy.compactMap { $0 as? CAShapeLayer }.first { $0.path != nil }?.fillColor
    }

    var pixels: [SIMD4<UInt8>] {
        guard let picture else { return [] }
        picture.lock(options: .readOnly, seed: nil)
        defer { picture.unlock(options: .readOnly, seed: nil) }
        return (0..<picture.height).flatMap { row in
            let line = picture.baseAddress.advanced(by: row * picture.bytesPerRow)
            return (0..<picture.width).map { line.load(fromByteOffset: $0 * 4, as: SIMD4<UInt8>.self) }
        }
    }

    var brightness: Double {
        pixels.reduce(0) { $0 + Double($1.x) + Double($1.y) + Double($1.z) } / Double(max(1, pixels.count))
    }

    var shownColor: StateColor? {
        if let fill = fallbackFill?.components, fill.count >= 3 {
            return StateColor(red: fill[0], green: fill[1], blue: fill[2])
        }
        return glimpse().color
    }

    func glimpse(at time: Double = 0) -> WidgetGlimpse {
        WidgetGlimpse(time: time, pixels: pixels, width: picture?.width ?? 1)
    }

    func pictures(for duration: Duration) async -> [WidgetGlimpse] {
        let start = ContinuousClock.now
        var shown: IOSurface?
        var seen: [WidgetGlimpse] = []
        while ContinuousClock.now - start < duration {
            if let picture, picture !== shown {
                shown = picture
                seen.append(glimpse(at: (ContinuousClock.now - start) / .seconds(1)))
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return seen
    }

    func shows(_ expected: StateColor) -> Bool {
        guard let shown = shownColor?.nsColor else { return false }
        let wanted = expected.nsColor
        guard wanted.saturationComponent > 0.25 else { return shown.saturationComponent < 0.25 }
        let turn = abs(shown.hueComponent - wanted.hueComponent)
        return shown.saturationComponent > 0.25 && min(turn, 1 - turn) < 0.04
    }

    func comesToShow(_ expected: StateColor) async -> Bool { await comesTo { self.shows(expected) } }

    func comesTo(within limit: Duration = .seconds(2), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }
}

extension StateColor {
    func distance(to other: StateColor) -> Double {
        abs(red - other.red) + abs(green - other.green) + abs(blue - other.blue)
    }
}

struct WidgetGlimpse {
    private static let patchSide = 5

    let time: Double
    let pixels: [SIMD4<UInt8>]
    var width = 1

    var color: StateColor? {
        let total = pixels.reduce(into: SIMD3<Double>.zero) {
            $0 += SIMD3(Double($1.z), Double($1.y), Double($1.x))
        }
        guard total.max() > 0 else { return nil }
        return StateColor(red: total.x / total.max(), green: total.y / total.max(), blue: total.z / total.max())
    }

    var light: Double {
        pixels.reduce(0) { $0 + Double($1.x) + Double($1.y) + Double($1.z) } / Double(max(1, pixels.count))
    }

    func distance(to other: WidgetGlimpse) -> Double {
        let lit = zip(pixels, other.pixels).filter { $0.w > 25 || $1.w > 25 }
        let total = lit.reduce(0) { sum, pair in
            sum + (0..<4).reduce(0) { $0 + abs(Int(pair.0[$1]) - Int(pair.1[$1])) }
        }
        return Double(total) / Double(max(1, lit.count * 4))
    }

    private var patches: [SIMD4<Double>] {
        let across = (width + Self.patchSide - 1) / Self.patchSide
        var sums: [SIMD4<Double>] = []
        for (index, pixel) in pixels.enumerated() {
            let patch = index / width / Self.patchSide * across + index % width / Self.patchSide
            while sums.count <= patch { sums.append(.zero) }
            sums[patch] += SIMD4<Double>(pixel)
        }
        return sums
    }

    func reshaped(from other: WidgetGlimpse) -> Double {
        zip(patches, other.patches).reduce(0) { total, pair in
            let change = pair.0 - pair.1
            return total + (change * change).sum().squareRoot()
        } / Double(max(1, pixels.count))
    }

    func share(changedFrom other: WidgetGlimpse, by threshold: Int = 12) -> Double {
        let lit = zip(pixels, other.pixels).filter { $0.w > 25 || $1.w > 25 }
        let changed = lit.count { now, before in
            (0..<4).contains { abs(Int(now[$0]) - Int(before[$0])) >= threshold }
        }
        return Double(changed) / Double(max(1, lit.count))
    }
}

@MainActor
extension [Double] {
    func time(reaching share: Double) -> Double {
        let settled = suffix(12).reduce(0, +) / 12
        let goal = self[0] + share * (settled - self[0])
        let rises = settled > self[0]
        guard let after = indices.dropFirst().first(where: { rises ? self[$0] >= goal : self[$0] <= goal }) else {
            return .infinity
        }
        let part = (goal - self[after - 1]) / (self[after] - self[after - 1])
        return (Double(after - 1) + part) * WidgetMotionPace.firstStep
    }
}

extension [WidgetGlimpse] {
    func unrest(in window: ClosedRange<Double>) -> Double {
        let steps = zip(dropFirst(), self).filter { later, _ in window.contains(later.time) }
            .map { later, earlier in later.distance(to: earlier) }
        return steps.reduce(0, +) / Double(Swift.max(1, steps.count))
    }
}

@MainActor
final class WidgetStage {
    private let motion: any WidgetMotion
    private let renderer: WidgetRenderer
    private let texture: any MTLTexture
    private var pace: WidgetMotionPace
    private var clock = 0.0

    init(style: WidgetStyle) async throws {
        motion = style.makeView().motion
        renderer = try await WidgetRendererCache.shared.renderer(for: motion.shader)
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: WidgetRenderer.pixelFormat, width: Int(motion.canvas.width),
            height: Int(motion.canvas.height), mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        texture = try #require(renderer.device.makeTexture(descriptor: description))
        pace = WidgetMotionPace(style: style)
    }

    var tint: StateColor { pace.tint }

    func play(
        _ input: WidgetAnimationInput, frames: Int, drawsAll: Bool = true, painting tint: StateColor? = nil
    ) throws -> [WidgetGlimpse] {
        pace.enter(input.state, at: clock)
        var drawn: [WidgetGlimpse] = []
        for frame in 1...frames {
            clock += WidgetMotionPace.firstStep
            var next = pace.frame(input, after: WidgetMotionPace.firstStep, at: clock, reduced: false)
            if let tint { next.tint = tint }
            motion.advance(next)
            if drawsAll || frame == frames { drawn.append(try draw()) }
        }
        return drawn
    }

    private func draw() throws -> WidgetGlimpse {
        let commands = try #require(renderer.encode(motion, into: WidgetRenderer.pass(into: texture)))
        commands.commit()
        commands.waitUntilCompleted()
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: texture.width * texture.height)
        pixels.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            texture.getBytes(
                base, bytesPerRow: texture.width * 4,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return WidgetGlimpse(time: clock, pixels: pixels, width: texture.width)
    }
}

final class ScreenedPanel: NSPanel {
    var isOnScreen = true {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }

    override var occlusionState: NSWindow.OcclusionState { isOnScreen ? .visible : [] }

    init(size: CGSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        orderFrontImperceptibly()
    }
}

extension WidgetStyle {
    @MainActor
    func makeView(renderers: WidgetRendererCache = .shared) -> WidgetMotionView {
        let frame = NSRect(origin: .zero, size: widgetSize)
        switch self {
        case .fluid: return FluidWidgetView(frame: frame, renderers: renderers)
        case .matrix: return MatrixDotView(frame: frame, renderers: renderers)
        case .voiceBars: return VoiceBarsWidgetView(frame: frame, renderers: renderers)
        case .voiceWave: return VoiceWaveWidgetView(frame: frame, renderers: renderers)
        case .ember: return EmberWidgetView(frame: frame, renderers: renderers)
        }
    }
}
