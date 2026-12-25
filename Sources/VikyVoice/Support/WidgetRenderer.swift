import Foundation
import Metal
import QuartzCore

struct WidgetRenderer: Sendable {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState
    let companionPipeline: (any MTLRenderPipelineState)?
    let finish: WidgetFinish

    static func pass(into texture: any MTLTexture, slice: Int = 0) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].slice = slice
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    func encode(
        _ motion: any WidgetMotion,
        inkTone: InkTone = WidgetTheme.folioInkPalette.idle,
        inkShadow: StateColor? = nil,
        isDarkPaper: Bool = false,
        into pass: MTLRenderPassDescriptor
    ) -> (any MTLCommandBuffer)? {
        guard let commands = queue.makeCommandBuffer(),
            encode(
                motion, inkTone: inkTone, inkShadow: inkShadow, isDarkPaper: isDarkPaper,
                into: pass, on: commands)
        else { return nil }
        return commands
    }

    func encode(
        _ motion: any WidgetMotion,
        inkTone: InkTone = WidgetTheme.folioInkPalette.idle,
        inkShadow: StateColor? = nil,
        isDarkPaper: Bool = false,
        into pass: MTLRenderPassDescriptor,
        on commands: any MTLCommandBuffer
    ) -> Bool {
        guard let texture = pass.colorAttachments[0].texture,
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return false }
        encoder.setRenderPipelineState(pipeline)
        var uniforms = motion.uniforms
        let size = SIMD2(Float(texture.width), Float(texture.height))
        let scale = min(size.x / Float(motion.canvas.width), size.y / Float(motion.canvas.height))
        uniforms.viewport = SIMD4(size.x, size.y, scale, 0)
        if finish == .ink {
            uniforms.deep = inkTone.deep.uniform()
            uniforms.body = inkTone.body.uniform()
            uniforms.pale = inkTone.pale.uniform()
            let shadowColor = isDarkPaper ? (inkShadow ?? inkTone.deep) : inkTone.deep
            uniforms.shadow = SIMD4(
                Float(shadowColor.red), Float(shadowColor.green), Float(shadowColor.blue), isDarkPaper ? 1 : 0)
        }
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<WidgetUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WidgetUniforms>.stride, index: 0)
        motion.draw(with: encoder, uniforms: uniforms, renderer: self)
        encoder.endEncoding()
        return true
    }

    static func make(
        shader: WidgetShader,
        finish: WidgetFinish,
        device: any MTLDevice,
        queue: any MTLCommandQueue,
        library: any MTLLibrary
    ) throws -> WidgetRenderer {
        let pipeline = try makePipeline(
            vertex: shader.vertexFunction,
            fragment: shader.fragmentFunction,
            additive: shader.addsLight(for: finish),
            device: device,
            library: library
        )
        let companion: (any MTLRenderPipelineState)? =
            finish == .ink && shader == .wave
            ? try makePipeline(
                vertex: WidgetInkShaders.ribbonVertexFunction,
                fragment: WidgetInkShaders.ribbonFragmentFunction,
                additive: false,
                device: device,
                library: library
            )
            : nil
        return WidgetRenderer(
            device: device,
            queue: queue,
            pipeline: pipeline,
            companionPipeline: companion,
            finish: finish
        )
    }

    static func makePipeline(
        vertex: String,
        fragment: String,
        additive: Bool,
        device: any MTLDevice,
        library: any MTLLibrary
    ) throws -> any MTLRenderPipelineState {
        guard let vertexFunction = library.makeFunction(name: vertex) else {
            throw WidgetRendererError.missingFunction(vertex)
        }
        guard let fragmentFunction = library.makeFunction(name: fragment) else {
            throw WidgetRendererError.missingFunction(fragment)
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = WidgetRenderer.pixelFormat
        attachment?.isBlendingEnabled = true
        attachment?.sourceRGBBlendFactor = .one
        attachment?.sourceAlphaBlendFactor = .one
        attachment?.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
        attachment?.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

struct WidgetUniforms: Sendable {
    var viewport = SIMD4<Float>.zero
    var motion = SIMD4<Float>.zero
    var tint = SIMD4<Float>.zero
    var detail = SIMD4<Float>.zero
    var deep = SIMD4<Float>.zero
    var body = SIMD4<Float>.zero
    var pale = SIMD4<Float>.zero
    var shadow = SIMD4<Float>.zero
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

    private struct PipelineKey: Hashable {
        let finish: WidgetFinish
        let shader: WidgetShader
    }

    private let makeDevice: @Sendable () -> (any MTLDevice)?
    private var device: (any MTLDevice)?
    private var queue: (any MTLCommandQueue)?
    private var libraries: [WidgetFinish: any MTLLibrary] = [:]
    private var renderers: [PipelineKey: WidgetRenderer] = [:]

    init(makeDevice: @escaping @Sendable () -> (any MTLDevice)?) {
        self.makeDevice = makeDevice
    }

    func renderer(for shader: WidgetShader, finish: WidgetFinish = .glow) throws -> WidgetRenderer {
        let key = PipelineKey(finish: finish, shader: shader)
        if let renderer = renderers[key] { return renderer }
        let library = try loadLibrary(for: finish)
        let renderer = try WidgetRenderer.make(
            shader: shader,
            finish: finish,
            device: library.device,
            queue: library.queue,
            library: library.functions
        )
        renderers[key] = renderer
        return renderer
    }

    private func loadLibrary(for finish: WidgetFinish) throws -> Library {
        let (device, queue) = try loadDevice()
        if let functions = libraries[finish] {
            return Library(device: device, queue: queue, functions: functions)
        }
        let functions = try device.makeLibrary(source: WidgetShader.source(for: finish), options: nil)
        libraries[finish] = functions
        return Library(device: device, queue: queue, functions: functions)
    }

    private func loadDevice() throws -> (any MTLDevice, any MTLCommandQueue) {
        if let device, let queue { return (device, queue) }
        guard let device = makeDevice(), let queue = device.makeCommandQueue() else {
            throw WidgetRendererError.noDevice
        }
        self.device = device
        self.queue = queue
        return (device, queue)
    }
}
