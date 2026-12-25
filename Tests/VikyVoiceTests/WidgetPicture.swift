import AppKit
import IOSurface
import Metal
import Testing

@testable import VikyVoice

@MainActor
extension WidgetMotionView {
    var picture: IOSurface? { layer?.sublayers?.lazy.compactMap { $0.contents as? IOSurface }.first }

    var displayedPicture: AnyObject? {
        guard let sublayer = layer?.sublayers?.first else { return nil }
        if let presented = sublayer.presentation()?.contents {
            return presented as AnyObject
        }
        return sublayer.contents as AnyObject?
    }

    var displayedContentsRect: CGRect {
        guard let sublayer = layer?.sublayers?.first else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        if let presented = sublayer.presentation() {
            return presented.contentsRect
        }
        return sublayer.contentsRect
    }

    private func asCGImage(_ value: AnyObject?) -> CGImage? {
        guard let value, CFGetTypeID(value) == CGImage.typeID else { return nil }
        return unsafeDowncast(value, to: CGImage.self)
    }

    var displayedPictureWidth: Int {
        if let surface = displayedPicture as? IOSurface {
            let rect = displayedContentsRect
            return max(1, Int((rect.width * CGFloat(surface.width)).rounded()))
        }
        if let image = asCGImage(displayedPicture) { return image.width }
        return 1
    }

    var fallbackFill: CGColor? {
        layer?.sublayers?.lazy.compactMap { $0 as? CAShapeLayer }.first { $0.path != nil }?.fillColor
    }

    var pixels: [SIMD4<UInt8>] {
        if let surface = displayedPicture as? IOSurface {
            surface.lock(options: .readOnly, seed: nil)
            defer { surface.unlock(options: .readOnly, seed: nil) }
            let rect = displayedContentsRect
            let startX = max(0, min(surface.width - 1, Int((rect.origin.x * CGFloat(surface.width)).rounded())))
            let startY = max(
                0,
                min(
                    surface.height - 1,
                    Int(((1 - rect.origin.y - rect.size.height) * CGFloat(surface.height)).rounded())))
            let tileW = max(1, min(surface.width - startX, Int((rect.size.width * CGFloat(surface.width)).rounded())))
            let tileH = max(
                1, min(surface.height - startY, Int((rect.size.height * CGFloat(surface.height)).rounded())))
            return (0..<tileH).flatMap { row in
                let line = surface.baseAddress.advanced(by: (startY + row) * surface.bytesPerRow)
                return (0..<tileW).map { line.load(fromByteOffset: (startX + $0) * 4, as: SIMD4<UInt8>.self) }
            }
        }
        if let image = asCGImage(displayedPicture),
            let rawData = image.dataProvider?.data,
            let bytes = CFDataGetBytePtr(rawData)
        {
            let width = image.width
            let height = image.height
            let rowBytes = image.bytesPerRow
            return (0..<height).flatMap { row in
                let line = bytes.advanced(by: row * rowBytes)
                return (0..<width).map { col in
                    let p = line.advanced(by: col * 4)
                    return SIMD4<UInt8>(p[0], p[1], p[2], p[3])
                }
            }
        }
        return []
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
        WidgetGlimpse(time: time, pixels: pixels, width: displayedPictureWidth)
    }

    func pictures(for duration: Duration) async -> [WidgetGlimpse] {
        let start = ContinuousClock.now
        var shown: AnyObject?
        var shownRect = CGRect.null
        var seen: [WidgetGlimpse] = []
        while ContinuousClock.now - start < duration {
            let current = displayedPicture
            let currentRect = displayedContentsRect
            if let current, current !== shown || currentRect != shownRect {
                shown = current
                shownRect = currentRect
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
    private let theme: WidgetTheme
    private var pace: WidgetMotionPace
    private var clock = 0.0

    convenience init(style: WidgetStyle, finish: WidgetFinish = .glow, scale: Int = 1) async throws {
        try await self.init(style: style, theme: WidgetTheme.forFinish(finish), scale: scale)
    }

    init(style: WidgetStyle, theme: WidgetTheme, scale: Int = 1) async throws {
        self.theme = theme
        motion = style.makeView(theme: theme).motion
        renderer = try await WidgetRendererCache.shared.renderer(for: motion.shader, finish: theme.finish)
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: WidgetRenderer.pixelFormat, width: Int(motion.canvas.width) * scale,
            height: Int(motion.canvas.height) * scale, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        texture = try #require(renderer.device.makeTexture(descriptor: description))
        pace = WidgetMotionPace(style: style, theme: theme)
    }

    var tint: StateColor { pace.tint }
    var canvasSize: CGSize { motion.canvas }
    var canvasFit: CGFloat { motion.fit }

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
        let commands = try #require(
            renderer.encode(
                motion, inkTone: pace.inkTone, inkShadow: theme.inkShadow, isDarkPaper: theme.isDark,
                into: WidgetRenderer.pass(into: texture)))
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
    func makeView(renderers: WidgetRendererCache = .shared, finish: WidgetFinish = .glow) -> WidgetMotionView {
        makeView(renderers: renderers, theme: WidgetTheme.forFinish(finish))
    }

    @MainActor
    func makeView(renderers: WidgetRendererCache = .shared, theme: WidgetTheme) -> WidgetMotionView {
        let frame = NSRect(origin: .zero, size: widgetSize)
        switch self {
        case .fluid: return FluidWidgetView(frame: frame, renderers: renderers, theme: theme)
        case .matrix: return MatrixDotView(frame: frame, renderers: renderers, theme: theme)
        case .voiceBars: return VoiceBarsWidgetView(frame: frame, renderers: renderers, theme: theme)
        case .voiceWave: return VoiceWaveWidgetView(frame: frame, renderers: renderers, theme: theme)
        case .ember: return EmberWidgetView(frame: frame, renderers: renderers, theme: theme)
        }
    }
}
