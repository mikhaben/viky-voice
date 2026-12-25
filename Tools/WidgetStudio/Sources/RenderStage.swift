import AppKit
import Metal
import SwiftUI

@MainActor
final class RenderStage {
    struct Picture {
        let image: CGImage
        let litShare: Double
        let brightness: Double
        let red: Double
        let green: Double
        let blue: Double
        let alphaSum: Double
        let maxChannel: UInt8
        let pixels: [UInt8]
        let width: Int
        let height: Int

        func contrast(against background: Color.Resolved) -> Double {
            let bgR = Double(background.red)
            let bgG = Double(background.green)
            let bgB = Double(background.blue)
            let bgLum = Self.relativeLuminance(r: bgR, g: bgG, b: bgB)
            var peakRatio = 1.0
            for start in stride(from: 0, to: pixels.count, by: 4) {
                let a = Double(pixels[start + 3]) / 255
                guard a > 0.35 else { continue }
                let r = Double(pixels[start + 2]) / 255 + bgR * (1 - a)
                let g = Double(pixels[start + 1]) / 255 + bgG * (1 - a)
                let b = Double(pixels[start]) / 255 + bgB * (1 - a)
                let lum = Self.relativeLuminance(r: r, g: g, b: b)
                let ratio = (max(lum, bgLum) + 0.05) / (min(lum, bgLum) + 0.05)
                if ratio > peakRatio { peakRatio = ratio }
            }
            return peakRatio
        }

        func inkCoverage(against background: Color.Resolved) -> Double {
            let bgR = Double(background.red)
            let bgG = Double(background.green)
            let bgB = Double(background.blue)
            var totalDelta = 0.0
            for start in stride(from: 0, to: pixels.count, by: 4) {
                let a = Double(pixels[start + 3]) / 255
                guard a > 0 else { continue }
                let r = Double(pixels[start + 2]) / 255 + bgR * (1 - a)
                let g = Double(pixels[start + 1]) / 255 + bgG * (1 - a)
                let b = Double(pixels[start]) / 255 + bgB * (1 - a)
                totalDelta += abs(r - bgR) + abs(g - bgG) + abs(b - bgB)
            }
            return totalDelta / Double(max(1, width * height))
        }

        var verticalSpan: Double {
            var top = height
            var bottom = -1
            for y in 0..<height {
                let rowStart = y * width * 4
                for x in 0..<width where pixels[rowStart + x * 4 + 3] >= 90 {
                    if y < top { top = y }
                    if y > bottom { bottom = y }
                    break
                }
            }
            guard bottom >= top else { return 0 }
            return Double(bottom - top + 1) / Double(max(1, height))
        }

        var meanInkRGB: SIMD3<Double>? {
            var sum = SIMD3<Double>.zero
            var weight = 0.0
            for start in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Double(pixels[start + 3]) / 255
                guard alpha >= 0.55 else { continue }
                let color = SIMD3(
                    min(1, Double(pixels[start + 2]) / 255 / alpha),
                    min(1, Double(pixels[start + 1]) / 255 / alpha),
                    min(1, Double(pixels[start]) / 255 / alpha))
                sum += color * alpha
                weight += alpha
            }
            return weight > 0 ? sum / weight : nil
        }

        var meanSaturation: Double? {
            var sum = 0.0
            var weight = 0.0
            for start in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Double(pixels[start + 3]) / 255
                guard alpha >= 0.35 else { continue }
                let r = min(1, Double(pixels[start + 2]) / 255 / alpha)
                let g = min(1, Double(pixels[start + 1]) / 255 / alpha)
                let b = min(1, Double(pixels[start]) / 255 / alpha)
                let top = max(r, max(g, b))
                let low = min(r, min(g, b))
                let sat = top > 0 ? (top - low) / top : 0
                sum += sat * alpha
                weight += alpha
            }
            return weight > 0 ? sum / weight : nil
        }

        func paletteDistance(to tone: InkTone) -> Double {
            let deep = Self.vector(tone.deep)
            let body = Self.vector(tone.body)
            let pale = Self.vector(tone.pale)
            var sum = 0.0
            var weight = 0.0
            for start in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Double(pixels[start + 3]) / 255
                guard alpha >= 0.55 else { continue }
                let color = SIMD3(
                    min(1, Double(pixels[start + 2]) / 255 / alpha),
                    min(1, Double(pixels[start + 1]) / 255 / alpha),
                    min(1, Double(pixels[start]) / 255 / alpha))
                let dist = min(
                    Self.segmentDistance(color, deep, body),
                    Self.segmentDistance(color, body, pale))
                sum += dist * alpha
                weight += alpha
            }
            return weight > 0 ? sum / weight : 1
        }

        private static func vector(_ color: StateColor) -> SIMD3<Double> {
            SIMD3(color.red, color.green, color.blue)
        }

        private static func segmentDistance(_ point: SIMD3<Double>, _ start: SIMD3<Double>, _ end: SIMD3<Double>)
            -> Double
        {
            let span = end - start
            let lengthSquared = (span * span).sum()
            let t = lengthSquared > 0 ? min(1, max(0, ((point - start) * span).sum() / lengthSquared)) : 0
            let delta = point - (start + span * t)
            return (delta * delta).sum().squareRoot()
        }

        private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
            func linear(_ c: Double) -> Double {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
    }

    private let motion: any WidgetMotion
    private let renderer: WidgetRenderer
    private let texture: any MTLTexture
    private let theme: WidgetTheme
    private var pace: WidgetMotionPace
    private var clock = 0.0

    convenience init(style: WidgetStyle, scale: Int, finish: WidgetFinish = .glow) async throws {
        try await self.init(style: style, scale: scale, theme: WidgetTheme.forFinish(finish))
    }

    init(style: WidgetStyle, scale: Int, theme: WidgetTheme) async throws {
        self.theme = theme
        motion = WidgetLens(style: style, density: 1, theme: theme).motionView.motion
        renderer = try await WidgetRendererCache.shared.renderer(for: motion.shader, finish: theme.finish)
        pace = WidgetMotionPace(style: style, theme: theme)
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: WidgetRenderer.pixelFormat, width: Int(motion.canvas.width) * scale,
            height: Int(motion.canvas.height) * scale, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        guard let texture = renderer.device.makeTexture(descriptor: description) else {
            throw CaptureFailure(errorDescription: "no texture for \(style.label)")
        }
        self.texture = texture
    }

    func play(_ state: WidgetVisualState, decibels: Float, seconds: Double) throws -> Picture {
        let level = state == .speaking ? AudioLevelMath.normalizeLevel(decibels) : decibels
        let input = WidgetAnimationInput(state: state, levelProvider: state.isVoiceReactive ? { level } : nil)
        pace.enter(state, at: clock)
        for _ in 0..<Int(seconds * 60) {
            clock += WidgetMotionPace.firstStep
            motion.advance(pace.frame(input, after: WidgetMotionPace.firstStep, at: clock, reduced: false))
        }
        return try draw()
    }

    private func draw() throws -> Picture {
        guard
            let commands = renderer.encode(
                motion, inkTone: pace.inkTone, inkShadow: theme.inkShadow, isDarkPaper: theme.isDark,
                into: WidgetRenderer.pass(into: texture))
        else {
            throw CaptureFailure(errorDescription: "no command buffer")
        }
        commands.commit()
        commands.waitUntilCompleted()
        let width = texture.width
        let height = texture.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        var sums = SIMD4<Double>.zero
        var lit = 0
        var maxChannel: UInt8 = 0
        for start in stride(from: 0, to: pixels.count, by: 4) {
            let b = pixels[start]
            let g = pixels[start + 1]
            let r = pixels[start + 2]
            let a = pixels[start + 3]
            sums += SIMD4(Double(b), Double(g), Double(r), Double(a))
            let peak = max(b, g, r)
            if peak > 25 { lit += 1 }
            if a > 200, peak > maxChannel { maxChannel = peak }
        }
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CaptureFailure(errorDescription: "no picture") }
        return Picture(
            image: image, litShare: Double(lit) / Double(width * height), brightness: sums.x + sums.y + sums.z,
            red: sums.z, green: sums.y, blue: sums.x, alphaSum: sums.w, maxChannel: maxChannel,
            pixels: pixels, width: width, height: height)
    }
}

struct ContactSheet {
    private let cell: CGSize
    private let context: CGContext?
    private let rows: Int

    init(
        columns: Int, rows: Int, cell: CGSize = CGSize(width: 264, height: 160),
        background: CGColor = CGColor(srgbRed: 0.07, green: 0.066, blue: 0.086, alpha: 1)
    ) {
        self.cell = cell
        self.rows = rows
        context = Self.canvas(CGSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows)))
        context?.setFillColor(background)
        context?.fill(context?.boundingBoxOfClipPath ?? .zero)
    }

    static func canvas(_ size: CGSize) -> CGContext? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
    }

    mutating func place(_ image: CGImage, column: Int, row: Int) {
        let size = CGSize(width: image.width, height: image.height)
        let fit = min(1, min((cell.width - 16) / max(1, size.width), (cell.height - 16) / max(1, size.height)))
        let drawn = CGSize(width: size.width * fit, height: size.height * fit)
        context?.draw(
            image,
            in: CGRect(
                x: cell.width * (CGFloat(column) + 0.5) - drawn.width / 2,
                y: cell.height * (CGFloat(rows - row) - 0.5) - drawn.height / 2,
                width: drawn.width, height: drawn.height))
    }

    func save(to file: URL) throws { try context?.makeImage()?.savePNG(to: file) }
}

extension CGImage {
    func savePNG(to file: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: self).representation(using: .png, properties: [:]) else {
            throw CaptureFailure(errorDescription: "could not encode \(file.lastPathComponent)")
        }
        try data.write(to: file)
    }
}
