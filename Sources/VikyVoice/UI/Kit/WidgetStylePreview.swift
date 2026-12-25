import AppKit
import Metal

@MainActor
final class WidgetStylePreviewCache {
    static let shared = WidgetStylePreviewCache()

    private struct CacheKey: Hashable {
        let style: WidgetStyle
        let colors: ThemeColors
        let isDark: Bool
    }

    private struct PipelineKey: Hashable {
        let shader: WidgetShader
        let finish: WidgetFinish
    }

    private static let sampleDecibels: Float = -16
    private static let sampleSteps = 42
    private static let textureScale = 2

    private var images: [CacheKey: NSImage] = [:]
    private var device: (any MTLDevice)?
    private var queue: (any MTLCommandQueue)?
    private var libraries: [WidgetFinish: any MTLLibrary] = [:]
    private var renderers: [PipelineKey: WidgetRenderer] = [:]
    private(set) var localShaderCompilationsForTesting = 0

    func warm(_ finish: WidgetFinish) async {
        for style in WidgetStyle.allCases {
            let shader = Self.makeMotion(style).shader
            let key = PipelineKey(shader: shader, finish: finish)
            guard renderers[key] == nil,
                let renderer = try? await WidgetRendererCache.shared.renderer(for: shader, finish: finish)
            else { continue }
            renderers[key] = renderer
        }
    }

    var hasRetainedMetalResourcesForTesting: Bool {
        device != nil || queue != nil || !libraries.isEmpty || !renderers.isEmpty
    }

    func releaseMetalResources() {
        device = nil
        queue = nil
        libraries.removeAll()
        renderers.removeAll()
    }

    func image(for style: WidgetStyle, finish: WidgetFinish) -> NSImage {
        image(for: style, colors: finish == .ink ? .lilac : .dusk, isDark: finish == .glow)
    }

    func image(for style: WidgetStyle, colors: ThemeColors, isDark: Bool) -> NSImage {
        let key = CacheKey(style: style, colors: colors, isDark: isDark)
        if let cached = images[key] { return cached }
        let widgetTheme = WidgetTheme.resolved(colors: colors, isDark: isDark)
        let rendered = renderStill(style: style, widgetTheme: widgetTheme)
        images[key] = rendered
        return rendered
    }

    private func renderStill(style: WidgetStyle, widgetTheme: WidgetTheme) -> NSImage {
        let motion = Self.makeMotion(style)
        var pace = WidgetMotionPace(style: style, theme: widgetTheme)
        let input = WidgetAnimationInput(state: .recording, levelProvider: { Self.sampleDecibels })
        var clock = 0.0
        pace.enter(.recording, at: clock)
        for _ in 0..<Self.sampleSteps {
            clock += WidgetMotionPace.firstStep
            motion.advance(pace.frame(input, after: WidgetMotionPace.firstStep, at: clock, reduced: false))
        }

        if let cgImage = renderMetal(motion: motion, inkTone: pace.inkTone, widgetTheme: widgetTheme) {
            return NSImage(cgImage: cgImage, size: motion.canvas)
        }
        return renderFallback(motion: motion, color: pace.tint)
    }

    private func renderMetal(motion: any WidgetMotion, inkTone: InkTone, widgetTheme: WidgetTheme) -> CGImage? {
        guard let renderer = syncRenderer(for: motion.shader, finish: widgetTheme.finish) else { return nil }
        let width = max(1, Int((motion.canvas.width * CGFloat(Self.textureScale)).rounded()))
        let height = max(1, Int((motion.canvas.height * CGFloat(Self.textureScale)).rounded()))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: WidgetRenderer.pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let texture = renderer.device.makeTexture(descriptor: descriptor),
            let commands = renderer.encode(
                motion,
                inkTone: inkTone,
                inkShadow: widgetTheme.inkShadow,
                isDarkPaper: widgetTheme.isDark,
                into: WidgetRenderer.pass(into: texture)
            )
        else { return nil }
        commands.commit()
        commands.waitUntilCompleted()

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &pixels,
            bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(pixels) as CFData)
        else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func syncRenderer(for shader: WidgetShader, finish: WidgetFinish) -> WidgetRenderer? {
        let key = PipelineKey(shader: shader, finish: finish)
        if let cached = renderers[key] { return cached }
        guard let (device, queue) = loadDevice() else { return nil }
        let library: any MTLLibrary
        if let cached = libraries[finish] {
            library = cached
        } else {
            localShaderCompilationsForTesting += 1
            guard let compiled = try? device.makeLibrary(source: WidgetShader.source(for: finish), options: nil) else {
                return nil
            }
            libraries[finish] = compiled
            library = compiled
        }
        guard
            let built = try? WidgetRenderer.make(
                shader: shader,
                finish: finish,
                device: device,
                queue: queue,
                library: library
            )
        else { return nil }
        renderers[key] = built
        return built
    }

    private func loadDevice() -> (any MTLDevice, any MTLCommandQueue)? {
        if let device, let queue { return (device, queue) }
        guard let device = MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue()
        else { return nil }
        self.device = device
        self.queue = queue
        return (device, queue)
    }

    private func renderFallback(motion: any WidgetMotion, color: StateColor) -> NSImage {
        let size = motion.canvas
        return NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.scaleBy(x: 1, y: -1)
            context.addPath(motion.silhouette)
            context.setFillColor(color.cgColor)
            context.fillPath(using: .evenOdd)
            return true
        }
    }

    private static func makeMotion(_ style: WidgetStyle) -> any WidgetMotion {
        switch style {
        case .fluid: FluidMotion()
        case .matrix: MatrixMotion()
        case .voiceBars: VoiceBarsMotion()
        case .voiceWave: VoiceWaveMotion()
        case .ember: EmberMotion()
        }
    }
}
