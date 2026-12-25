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
    private static let sRGBPropertyList = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList()

    let layer = CALayer()
    var catchUp: (() -> Void)?
    var isParked = false
    private(set) var isBehind = false
    private(set) var bufferAllocationCount = 0
    var allocatedBufferCount: Int { buffers.count }
    var pixelSize: (width: Int, height: Int) { pixels }
    private var buffers: [Buffer] = []
    private var buffersDeviceID: UInt64?
    private var generation = 0
    private var shown: Int?
    private var pixels = (width: 0, height: 0)

    init() {
        layer.isOpaque = false
        layer.contentsGravity = .resize
        layer.actions = [
            "contents": NSNull(), "contentsRect": NSNull(), "bounds": NSNull(),
            "position": NSNull(), "contentsScale": NSNull(),
        ]
    }

    func resize(to size: CGSize) {
        let next = (width: Int(size.width), height: Int(size.height))
        guard next != pixels else { return }
        pixels = next
        generation += 1
        buffers = []
        buffersDeviceID = nil
        shown = nil
    }

    func clear() {
        layer.contents = nil
        generation += 1
        buffers = []
        buffersDeviceID = nil
        shown = nil
        isBehind = false
    }

    func retainSingleSpareBuffer(on device: (any MTLDevice)? = nil) {
        generation += 1
        shown = nil
        isBehind = false
        if let index = buffers.indices.first(where: { !buffers[$0].isRendering && !buffers[$0].surface.isInUse })
            ?? buffers.indices.first
        {
            var spare = buffers[index]
            spare.isRendering = false
            spare.isDiscarded = false
            buffers = [spare]
        } else if let device, let spare = makeBuffer(on: device) {
            buffers = [spare]
            buffersDeviceID = device.registryID
            bufferAllocationCount += 1
        } else {
            buffers = []
            buffersDeviceID = nil
        }
    }

    func invalidateDisplay() {
        layer.contents = nil
        isBehind = false
        discardUnfinishedPictures()
    }

    func draw(
        _ motion: any WidgetMotion,
        inkTone: InkTone = WidgetTheme.folioInkPalette.idle,
        inkShadow: StateColor? = nil,
        isDarkPaper: Bool = false,
        with renderer: WidgetRenderer
    ) -> Bool {
        if buffersDeviceID != renderer.device.registryID {
            buffers = []
            buffersDeviceID = nil
            shown = nil
        }
        var free = buffers.indices.first { index in
            index != shown && !buffers[index].isRendering && !buffers[index].surface.isInUse
        }
        if free == nil, buffers.count < Self.bufferCount, let created = makeBuffer(on: renderer.device) {
            if buffers.isEmpty {
                buffersDeviceID = renderer.device.registryID
                bufferAllocationCount += 1
            }
            buffers.append(created)
            free = buffers.count - 1
        }
        guard let free,
            let commands = renderer.encode(
                motion, inkTone: inkTone, inkShadow: inkShadow, isDarkPaper: isDarkPaper, into: buffers[free].pass)
        else {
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

    private func makeBuffer(on device: any MTLDevice) -> Buffer? {
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: WidgetRenderer.pixelFormat, width: pixels.width, height: pixels.height, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        guard
            let surface = IOSurface(properties: [
                .width: pixels.width, .height: pixels.height, .bytesPerElement: 4,
                .pixelFormat: kCVPixelFormatType_32BGRA,
            ]), let texture = device.makeTexture(descriptor: description, iosurface: surface, plane: 0)
        else { return nil }
        if let space = Self.sRGBPropertyList { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space) }
        return Buffer(surface: surface, pass: WidgetRenderer.pass(into: texture))
    }
}
