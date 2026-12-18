import AppKit
import IOSurface
import Metal

@MainActor
final class WidgetSurface {
    private struct Buffer {
        let surface: IOSurface
        let pass: MTLRenderPassDescriptor
        var isRendering = false
        var isDiscarded = false
    }

    private static let bufferCount = 3

    let layer = CALayer()
    var catchUp: (() -> Void)?
    var isParked = false
    private(set) var isBehind = false
    private var buffers: [Buffer] = []
    private var generation = 0
    private var shown: Int?
    private var pixels = (width: 0, height: 0)

    init() {
        layer.isOpaque = false
        layer.contentsGravity = .resize
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull()]
    }

    func resize(to size: CGSize) {
        let next = (width: Int(size.width), height: Int(size.height))
        guard next != pixels else { return }
        pixels = next
        generation += 1
        buffers = []
        shown = nil
    }

    func clear() {
        layer.contents = nil
        generation += 1
        buffers = []
        shown = nil
        isBehind = false
    }

    func draw(_ motion: any WidgetMotion, with renderer: WidgetRenderer) -> Bool {
        if buffers.isEmpty { buffers = makeBuffers(on: renderer.device) }
        guard !buffers.isEmpty else { return false }
        let free = buffers.indices.first { index in
            index != shown && !buffers[index].isRendering && !buffers[index].surface.isInUse
        }
        guard let free, let commands = renderer.encode(motion, into: buffers[free].pass) else {
            isBehind = true
            return layer.contents != nil
        }
        isBehind = false
        buffers[free].isRendering = true
        let generation = generation
        commands.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async { self?.finish(free, generation: generation) }
        }
        commands.commit()
        return layer.contents != nil
    }

    func discardUnfinishedPictures() {
        for index in buffers.indices where buffers[index].isRendering { buffers[index].isDiscarded = true }
    }

    private func finish(_ index: Int, generation: Int) {
        guard generation == self.generation else { return }
        let isDiscarded = buffers[index].isDiscarded
        buffers[index].isRendering = false
        buffers[index].isDiscarded = false
        guard !isParked else { return }
        guard !isDiscarded else {
            if isBehind { catchUp?() }
            return
        }
        shown = index
        let isFirst = layer.contents == nil
        layer.contents = buffers[index].surface
        if isFirst || isBehind { catchUp?() }
    }

    private func makeBuffers(on device: any MTLDevice) -> [Buffer] {
        guard pixels.width > 0, pixels.height > 0 else { return [] }
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: WidgetRenderer.pixelFormat, width: pixels.width, height: pixels.height, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        let space = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList()
        let made = (0..<Self.bufferCount).compactMap { _ -> Buffer? in
            guard
                let surface = IOSurface(properties: [
                    .width: pixels.width, .height: pixels.height, .bytesPerElement: 4,
                    .pixelFormat: kCVPixelFormatType_32BGRA,
                ]), let texture = device.makeTexture(descriptor: description, iosurface: surface, plane: 0)
            else { return nil }
            if let space { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space) }
            return Buffer(surface: surface, pass: WidgetRenderer.pass(into: texture))
        }
        return made.count == Self.bufferCount ? made : []
    }
}
