import AppKit
import Metal
import QuartzCore

@MainActor
final class LayerRenderMeter {
    private let queue: any MTLCommandQueue
    private let texture: any MTLTexture
    private let renderer: CARenderer
    private let bounds: CGRect

    init?(layer: CALayer, scale: CGFloat) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let size = layer.bounds.size
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Int(size.width * scale), height: Int(size.height * scale),
            mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        self.queue = queue
        self.texture = texture
        renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        bounds = CGRect(x: 0, y: 0, width: CGFloat(texture.width), height: CGFloat(texture.height))
        let root = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.bounds = CGRect(origin: .zero, size: size)
        root.anchorPoint = .zero
        root.position = .zero
        root.transform = CATransform3DMakeScale(scale, scale, 1)
        layer.removeFromSuperlayer()
        layer.anchorPoint = .zero
        layer.position = .zero
        root.addSublayer(layer)
        renderer.layer = root
        renderer.bounds = bounds
        CATransaction.commit()
        CATransaction.flush()
    }

    func render(frames: Int, damage: CGRect? = nil) {
        for _ in 0..<frames {
            renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            renderer.addUpdate(damage ?? bounds)
            renderer.render()
            renderer.endFrame()
        }
        guard let last = queue.makeCommandBuffer() else { return }
        last.commit()
        last.waitUntilCompleted()
    }

    func gpuMillisecondsPerFrame(frames: Int, damage: CGRect? = nil) async -> Double {
        render(frames: 4, damage: damage)
        try? await Task.sleep(for: .milliseconds(60))
        let before = PerformanceMeters.ownGPU()
        render(frames: frames, damage: damage)
        try? await Task.sleep(for: .milliseconds(60))
        return (PerformanceMeters.ownGPU() - before) / Double(frames)
    }

    func writePicture(to url: URL) throws {
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(
            &bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height),
            mipmapLevel: 0)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let image = CGImage(
                width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: texture.width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return }
        try data.write(to: url)
    }
}
