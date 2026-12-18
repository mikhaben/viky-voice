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
    }

    private let motion: any WidgetMotion
    private let renderer: WidgetRenderer
    private let texture: any MTLTexture
    private var pace: WidgetMotionPace
    private var clock = 0.0

    init(style: WidgetStyle, scale: Int) async throws {
        motion = WidgetLens(style: style, density: 1).motionView.motion
        renderer = try await WidgetRendererCache.shared.renderer(for: motion.shader)
        pace = WidgetMotionPace(style: style)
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
        guard let commands = renderer.encode(motion, into: WidgetRenderer.pass(into: texture)) else {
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
        for start in stride(from: 0, to: pixels.count, by: 4) {
            sums += SIMD4(
                Double(pixels[start]), Double(pixels[start + 1]), Double(pixels[start + 2]), Double(pixels[start + 3]))
            if max(pixels[start], pixels[start + 1], pixels[start + 2]) > 25 { lit += 1 }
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
            red: sums.z, green: sums.y, blue: sums.x)
    }
}

struct ContactSheet {
    private static let cell = CGSize(width: 264, height: 160)
    private let context: CGContext?
    private let rows: Int

    init(columns: Int, rows: Int) {
        self.rows = rows
        context = Self.canvas(
            CGSize(width: Self.cell.width * CGFloat(columns), height: Self.cell.height * CGFloat(rows)))
        context?.setFillColor(CGColor(srgbRed: 0.07, green: 0.066, blue: 0.086, alpha: 1))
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
        context?.draw(
            image,
            in: CGRect(
                x: Self.cell.width * (CGFloat(column) + 0.5) - size.width / 2,
                y: Self.cell.height * (CGFloat(rows - row) - 0.5) - size.height / 2, width: size.width,
                height: size.height))
    }

    func save(to file: URL) throws { try context?.makeImage()?.savePNG(to: file) }
}

@MainActor
enum IconArt {
    private static let side: CGFloat = 1024
    private static let plate: CGFloat = 824

    static func save(to file: URL) async throws {
        let stage = try await RenderStage(style: .ember, scale: 16)
        let ember = try stage.play(.recording, decibels: -16, seconds: 1.4).image
        let context = ContactSheet.canvas(CGSize(width: side, height: side))
        let inset = (side - plate) / 2
        let shape = RoundedRectangle(cornerRadius: 186, style: .continuous)
            .path(in: CGRect(x: inset, y: inset, width: plate, height: plate)).cgPath
        context?.addPath(shape)
        context?.setFillColor(EmberCaptionView.surfaceColor.cgColor)
        context?.fillPath()
        let width = CGFloat(ember.width)
        context?.draw(ember, in: CGRect(x: (side - width) / 2, y: (side - width) / 2, width: width, height: width))
        try context?.makeImage()?.savePNG(to: file)
    }
}

extension CGImage {
    fileprivate func savePNG(to file: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: self).representation(using: .png, properties: [:]) else {
            throw CaptureFailure(errorDescription: "could not encode \(file.lastPathComponent)")
        }
        try data.write(to: file)
    }
}
