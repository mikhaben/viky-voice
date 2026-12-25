import CoreGraphics
import Foundation
import IOSurface
import Metal
import QuartzCore

enum WidgetMotionSnapshot: Sendable {
    case fluid(FluidMotion.State)
    case matrix(MatrixMotion.State)
    case voiceBars(VoiceBarsMotion.State)
    case voiceWave(VoiceWaveMotion.State)
    case ember(EmberMotion.State)

    func makeMotion() -> any WidgetMotion {
        let motion: any WidgetMotion =
            switch self {
            case .fluid: FluidMotion()
            case .matrix: MatrixMotion()
            case .voiceBars: VoiceBarsMotion()
            case .voiceWave: VoiceWaveMotion()
            case .ember: EmberMotion()
            }
        motion.restore(from: self)
        return motion
    }
}

struct WidgetIdleCheckpoint: Sendable {
    let clock: Double
    let pace: WidgetMotionPace
    let motion: WidgetMotionSnapshot
}

struct WidgetIdleStretch {
    static let unitContentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    let spriteSheet: IOSurface
    let frameWidth: Int
    let frameHeight: Int
    let columns: Int
    let rows: Int
    let frameCount: Int
    let frameDuration: CFTimeInterval
    let beginTime: CFTimeInterval
    let startCheckpoint: WidgetIdleCheckpoint
    let checkpoints: [WidgetIdleCheckpoint]
    let endCheckpoint: WidgetIdleCheckpoint

    var duration: CFTimeInterval { Double(frameCount) * frameDuration }
    var endTime: CFTimeInterval { beginTime + duration }

    func frameIndex(at now: CFTimeInterval) -> Int {
        guard frameCount > 0 else { return 0 }
        let raw = Int(floor((now - beginTime) / frameDuration))
        return min(frameCount - 1, max(0, raw))
    }

    func contentsRect(for index: Int) -> CGRect {
        guard frameCount > 0, columns > 0, rows > 0 else { return Self.unitContentsRect }
        let clamped = min(frameCount - 1, max(0, index))
        let col = clamped % columns
        let row = clamped / columns
        return CGRect(
            x: CGFloat(col) / CGFloat(columns),
            y: CGFloat(rows - 1 - row) / CGFloat(rows),
            width: 1.0 / CGFloat(columns),
            height: 1.0 / CGFloat(rows)
        )
    }

    func frameImage(at index: Int) -> CGImage? {
        guard frameCount > 0, frameWidth > 0, frameHeight > 0, let space = WidgetIdleStretchBuilder.colorSpace else {
            return nil
        }
        let clamped = min(frameCount - 1, max(0, index))
        let col = clamped % columns
        let row = clamped / columns
        let rowBytes = frameWidth * 4
        var data = Data(count: rowBytes * frameHeight)
        spriteSheet.lock(options: .readOnly, seed: nil)
        let srcBase = spriteSheet.baseAddress
        let srcBPR = spriteSheet.bytesPerRow
        let tileOrigin = srcBase.advanced(by: row * frameHeight * srcBPR + col * rowBytes)
        data.withUnsafeMutableBytes { dst in
            guard let dstBase = dst.baseAddress else { return }
            for line in 0..<frameHeight {
                memcpy(
                    dstBase.advanced(by: line * rowBytes),
                    tileOrigin.advanced(by: line * srcBPR),
                    rowBytes)
            }
        }
        spriteSheet.unlock(options: .readOnly, seed: nil)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: frameWidth, height: frameHeight, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: rowBytes, space: space, bitmapInfo: WidgetIdleStretchBuilder.bitmapInfo,
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func shownImage(at now: CFTimeInterval) -> CGImage? {
        guard frameCount > 0, now >= beginTime else { return nil }
        return frameImage(at: frameIndex(at: now))
    }

    func restore(
        at now: CFTimeInterval,
        into motion: any WidgetMotion,
        pace: inout WidgetMotionPace
    ) -> Double {
        guard now >= beginTime, frameCount > 0 else {
            motion.restore(from: startCheckpoint.motion)
            pace = startCheckpoint.pace
            return startCheckpoint.clock
        }
        let targetIndex = frameIndex(at: now)
        let checkpoint = checkpoints[min(checkpoints.count - 1, targetIndex)]
        motion.restore(from: checkpoint.motion)
        pace = checkpoint.pace
        return checkpoint.clock
    }

    func makeAnimation(frameRate: Float, layerBeginTime: CFTimeInterval) -> CAAnimation {
        let range = CAFrameRateRange(minimum: frameRate, maximum: frameRate, preferred: frameRate)
        let contentsAnim = CAKeyframeAnimation(keyPath: "contents")
        contentsAnim.values = [spriteSheet, spriteSheet]
        contentsAnim.calculationMode = .discrete
        contentsAnim.duration = duration
        contentsAnim.preferredFrameRateRange = range

        let rectAnim = CAKeyframeAnimation(keyPath: "contentsRect")
        rectAnim.values = (0..<frameCount).map { NSValue(rect: contentsRect(for: $0)) }
        rectAnim.calculationMode = .discrete
        rectAnim.duration = duration
        rectAnim.preferredFrameRateRange = range

        let group = CAAnimationGroup()
        group.animations = [contentsAnim, rectAnim]
        group.duration = duration
        group.beginTime = layerBeginTime
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        group.preferredFrameRateRange = range
        return group
    }

    nonisolated static func dispose(_ stretch: sending WidgetIdleStretch) {
        Task.detached(priority: .utility) {
            _ = stretch
        }
    }
}

struct WidgetIdlePlaybackPolicy: Sendable {
    static let standard = WidgetIdlePlaybackPolicy()

    let firstStretchFrames: Int
    let rollingStretchFrames: Int
    let prefetchLead: CFTimeInterval
    let render: @Sendable (WidgetIdleStretchBuilder.Spec) async -> sending WidgetIdleStretch?

    init(
        firstStretchFrames: Int = 24,
        rollingStretchFrames: Int = 120,
        prefetchLead: CFTimeInterval = 2.0,
        render: @escaping @Sendable (WidgetIdleStretchBuilder.Spec) async -> sending WidgetIdleStretch? =
            WidgetIdleStretchBuilder.render
    ) {
        self.firstStretchFrames = firstStretchFrames
        self.rollingStretchFrames = rollingStretchFrames
        self.prefetchLead = prefetchLead
        self.render = render
    }
}

struct WidgetIdleRetryBackoff: Sendable {
    let baseDelay: CFTimeInterval
    let maxDelay: CFTimeInterval
    private(set) var failureCount = 0
    private(set) var nextAttemptAt: CFTimeInterval = 0

    init(baseDelay: CFTimeInterval = 5.0, maxDelay: CFTimeInterval = 60.0) {
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    var currentDelay: CFTimeInterval {
        guard failureCount > 0 else { return 0 }
        let shift = min(failureCount - 1, 10)
        return min(maxDelay, baseDelay * Double(1 << shift))
    }

    func canAttempt(at now: CFTimeInterval) -> Bool {
        now >= nextAttemptAt
    }

    @discardableResult
    mutating func recordFailure(at now: CFTimeInterval) -> CFTimeInterval {
        failureCount += 1
        let delay = currentDelay
        nextAttemptAt = now + delay
        return delay
    }

    mutating func reset() {
        failureCount = 0
        nextAttemptAt = 0
    }
}

enum WidgetIdleStretchBuilder {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    static let bitmapInfo = CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    private static let framesPerChunk = 24
    private static let maxSheetDimension = 16384

    struct Spec: Sendable {
        let start: WidgetIdleCheckpoint
        let frameCount: Int
        let frameDuration: CFTimeInterval
        let beginTime: CFTimeInterval
        let width: Int
        let height: Int
        let theme: WidgetTheme
        let renderer: WidgetRenderer
        let priority: TaskPriority

        init(
            start: WidgetIdleCheckpoint,
            frameCount: Int,
            frameDuration: CFTimeInterval,
            beginTime: CFTimeInterval,
            width: Int,
            height: Int,
            theme: WidgetTheme,
            renderer: WidgetRenderer,
            priority: TaskPriority = .utility
        ) {
            self.start = start
            self.frameCount = frameCount
            self.frameDuration = frameDuration
            self.beginTime = beginTime
            self.width = width
            self.height = height
            self.theme = theme
            self.renderer = renderer
            self.priority = priority
        }
    }

    nonisolated static func render(_ spec: Spec) async -> sending WidgetIdleStretch? {
        guard spec.frameCount > 0, spec.width > 0, spec.height > 0 else { return nil }
        return await Task.detached(priority: spec.priority) { () -> sending WidgetIdleStretch? in
            await renderOffMain(spec)
        }.value
    }

    private nonisolated static func renderOffMain(_ spec: Spec) async -> sending WidgetIdleStretch? {
        guard !Task.isCancelled else { return nil }
        let maxColumns = max(1, Self.maxSheetDimension / spec.width)
        let columns = min(spec.frameCount, min(12, maxColumns))
        let rows = (spec.frameCount + columns - 1) / columns
        let sheetWidth = columns * spec.width
        let sheetHeight = rows * spec.height
        guard sheetWidth <= Self.maxSheetDimension, sheetHeight <= Self.maxSheetDimension else { return nil }
        guard
            let spriteSheet = IOSurface(properties: [
                .width: sheetWidth,
                .height: sheetHeight,
                .bytesPerElement: 4,
                .pixelFormat: kCVPixelFormatType_32BGRA,
            ])
        else { return nil }
        if let space = Self.colorSpace?.copyPropertyList() {
            IOSurfaceSetValue(spriteSheet, kIOSurfaceColorSpace, space)
        }

        let device = spec.renderer.device
        let align = max(16, device.minimumLinearTextureAlignment(for: WidgetRenderer.pixelFormat))
        let bytesPerRow = ((spec.width * 4 + align - 1) / align) * align
        let frameByteCount = bytesPerRow * spec.height
        let chunkCapacity = min(Self.framesPerChunk, spec.frameCount)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: WidgetRenderer.pixelFormat, width: spec.width, height: spec.height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let buffer = device.makeBuffer(length: frameByteCount * chunkCapacity, options: .storageModeShared)
        else { return nil }

        let textures: [any MTLTexture] = (0..<chunkCapacity).compactMap { slot in
            buffer.makeTexture(descriptor: descriptor, offset: slot * frameByteCount, bytesPerRow: bytesPerRow)
        }
        guard textures.count == chunkCapacity else { return nil }
        let passes = textures.map { WidgetRenderer.pass(into: $0) }

        let motion = spec.start.motion.makeMotion()
        var pace = spec.start.pace
        var clock = spec.start.clock
        var checkpoints: [WidgetIdleCheckpoint] = []
        checkpoints.reserveCapacity(spec.frameCount)
        let srcBase = buffer.contents()
        let copyRowBytes = spec.width * 4

        var offset = 0
        while offset < spec.frameCount {
            if Task.isCancelled { return nil }
            let chunkCount = min(chunkCapacity, spec.frameCount - offset)
            guard let commands = spec.renderer.queue.makeCommandBuffer() else { return nil }
            for slot in 0..<chunkCount {
                if Task.isCancelled { return nil }
                clock += spec.frameDuration
                let next = pace.frame(state: .idle, after: spec.frameDuration, at: clock, reduced: false)
                motion.advance(next)
                checkpoints.append(
                    WidgetIdleCheckpoint(clock: clock, pace: pace, motion: motion.snapshot()))
                guard
                    spec.renderer.encode(
                        motion, inkTone: pace.inkTone, inkShadow: spec.theme.inkShadow,
                        isDarkPaper: spec.theme.isDark, into: passes[slot], on: commands)
                else { return nil }
            }

            let completed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                commands.addCompletedHandler { cmd in
                    continuation.resume(returning: cmd.status == .completed)
                }
                commands.commit()
            }
            guard completed, !Task.isCancelled else { return nil }

            spriteSheet.lock(options: [], seed: nil)
            let dstBase = spriteSheet.baseAddress
            let dstBPR = spriteSheet.bytesPerRow
            for slot in 0..<chunkCount {
                let globalIndex = offset + slot
                let col = globalIndex % columns
                let row = globalIndex / columns
                let tileSrc = srcBase.advanced(by: slot * frameByteCount)
                let tileDst = dstBase.advanced(by: row * spec.height * dstBPR + col * copyRowBytes)
                for line in 0..<spec.height {
                    memcpy(
                        tileDst.advanced(by: line * dstBPR),
                        tileSrc.advanced(by: line * bytesPerRow),
                        copyRowBytes)
                }
            }
            spriteSheet.unlock(options: [], seed: nil)
            offset += chunkCount
        }

        guard !Task.isCancelled else { return nil }
        let endCheckpoint = WidgetIdleCheckpoint(clock: clock, pace: pace, motion: motion.snapshot())
        return WidgetIdleStretch(
            spriteSheet: spriteSheet, frameWidth: spec.width, frameHeight: spec.height,
            columns: columns, rows: rows, frameCount: spec.frameCount,
            frameDuration: spec.frameDuration, beginTime: spec.beginTime,
            startCheckpoint: spec.start, checkpoints: checkpoints, endCheckpoint: endCheckpoint)
    }
}
