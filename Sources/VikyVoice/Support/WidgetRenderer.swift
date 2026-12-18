import Foundation
import Metal
import QuartzCore

struct WidgetRenderer: Sendable {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState

    static func pass(into texture: any MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    @MainActor
    func encode(_ motion: any WidgetMotion, into pass: MTLRenderPassDescriptor) -> (any MTLCommandBuffer)? {
        guard let texture = pass.colorAttachments[0].texture,
            let commands = queue.makeCommandBuffer(),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        encoder.setRenderPipelineState(pipeline)
        var uniforms = motion.uniforms
        let size = SIMD2(Float(texture.width), Float(texture.height))
        let scale = min(size.x / Float(motion.canvas.width), size.y / Float(motion.canvas.height))
        uniforms.viewport = SIMD4(size.x, size.y, scale, 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<WidgetUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WidgetUniforms>.stride, index: 0)
        motion.draw(with: encoder)
        encoder.endEncoding()
        return commands
    }
}

struct WidgetUniforms {
    var viewport = SIMD4<Float>.zero
    var motion = SIMD4<Float>.zero
    var tint = SIMD4<Float>.zero
    var detail = SIMD4<Float>.zero
}

enum WidgetRendererError: Error {
    case noDevice
    case missingFunction(String)
}

actor WidgetRendererCache {
    static let shared = WidgetRendererCache(makeDevice: MTLCreateSystemDefaultDevice)

    private struct Library {
        let device: any MTLDevice
        let queue: any MTLCommandQueue
        let functions: any MTLLibrary
    }

    private let makeDevice: @Sendable () -> (any MTLDevice)?
    private var library: Library?
    private var renderers: [WidgetShader: WidgetRenderer] = [:]

    init(makeDevice: @escaping @Sendable () -> (any MTLDevice)?) {
        self.makeDevice = makeDevice
    }

    func renderer(for shader: WidgetShader) throws -> WidgetRenderer {
        if let renderer = renderers[shader] { return renderer }
        let library = try loadLibrary()
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try function(shader.vertexFunction, in: library)
        descriptor.fragmentFunction = try function(shader.fragmentFunction, in: library)
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = WidgetRenderer.pixelFormat
        attachment?.isBlendingEnabled = true
        attachment?.sourceRGBBlendFactor = .one
        attachment?.sourceAlphaBlendFactor = .one
        attachment?.destinationRGBBlendFactor = shader.addsLight ? .one : .oneMinusSourceAlpha
        attachment?.destinationAlphaBlendFactor = shader.addsLight ? .one : .oneMinusSourceAlpha
        let renderer = WidgetRenderer(
            device: library.device, queue: library.queue,
            pipeline: try library.device.makeRenderPipelineState(descriptor: descriptor))
        renderers[shader] = renderer
        return renderer
    }

    private func loadLibrary() throws -> Library {
        if let library { return library }
        guard let device = makeDevice(), let queue = device.makeCommandQueue() else {
            throw WidgetRendererError.noDevice
        }
        let loaded = Library(
            device: device, queue: queue,
            functions: try device.makeLibrary(source: WidgetShader.source, options: nil))
        library = loaded
        return loaded
    }

    private func function(_ name: String, in library: Library) throws -> any MTLFunction {
        guard let function = library.functions.makeFunction(name: name) else {
            throw WidgetRendererError.missingFunction(name)
        }
        return function
    }
}
