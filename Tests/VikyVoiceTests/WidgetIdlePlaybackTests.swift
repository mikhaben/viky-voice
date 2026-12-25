import AppKit
import CoreGraphics
import Foundation
import Metal
import QuartzCore
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget rolling render-server idle playback", .serialized, IsolatedSettings())
struct WidgetIdlePlaybackTests {
    private static func bytes(of image: CGImage) -> [UInt8] {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return [] }
        let rowBytes = image.width * 4
        if image.bytesPerRow == rowBytes {
            return Array(UnsafeBufferPointer(start: ptr, count: rowBytes * image.height))
        }
        var out: [UInt8] = []
        out.reserveCapacity(rowBytes * image.height)
        for row in 0..<image.height {
            let start = ptr.advanced(by: row * image.bytesPerRow)
            out.append(contentsOf: UnsafeBufferPointer(start: start, count: rowBytes))
        }
        return out
    }

    private static func makeMotion(for style: WidgetStyle) -> any WidgetMotion {
        switch style {
        case .fluid: FluidMotion()
        case .matrix: MatrixMotion()
        case .voiceBars: VoiceBarsMotion()
        case .voiceWave: VoiceWaveMotion()
        case .ember: EmberMotion()
        }
    }

    @Test("played stretch frames equal live Metal frames with 0 pixel difference across a stretch join")
    func stretchFramesEqualLiveAcrossJoin() async throws {
        let themes: [WidgetTheme] = [
            WidgetTheme.resolved(colors: .lilac, isDark: false),
            WidgetTheme.resolved(colors: .dusk, isDark: true),
        ]
        let dt = 1.0 / 12.0
        for theme in themes {
            for style in WidgetStyle.allCases {
                let liveMotion = Self.makeMotion(for: style)
                var livePace = WidgetMotionPace(style: style, theme: theme)
                let renderer = try await WidgetRendererCache.shared.renderer(
                    for: liveMotion.shader, finish: theme.finish)
                let texW = Int((liveMotion.canvas.width * liveMotion.fit * 2).rounded())
                let texH = Int((liveMotion.canvas.height * liveMotion.fit * 2).rounded())
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: WidgetRenderer.pixelFormat, width: texW, height: texH, mipmapped: false)
                desc.usage = .renderTarget
                desc.storageMode = .shared
                let liveTex = try #require(renderer.device.makeTexture(descriptor: desc))
                let livePass = WidgetRenderer.pass(into: liveTex)

                var clock = 0.0
                for _ in 0..<24 {
                    clock += dt
                    liveMotion.advance(livePace.frame(state: .idle, after: dt, at: clock, reduced: false))
                }
                let startCheckpoint = WidgetIdleCheckpoint(clock: clock, pace: livePace, motion: liveMotion.snapshot())

                let stretch1 = try #require(
                    await WidgetIdleStretchBuilder.render(
                        WidgetIdleStretchBuilder.Spec(
                            start: startCheckpoint, frameCount: 30, frameDuration: dt, beginTime: 100,
                            width: texW, height: texH, theme: theme, renderer: renderer)))
                let stretch2 = try #require(
                    await WidgetIdleStretchBuilder.render(
                        WidgetIdleStretchBuilder.Spec(
                            start: WidgetIdleCheckpoint(
                                clock: stretch1.endCheckpoint.clock,
                                pace: stretch1.endCheckpoint.pace, motion: stretch1.endCheckpoint.motion),
                            frameCount: 30, frameDuration: dt, beginTime: stretch1.endTime,
                            width: texW, height: texH, theme: theme, renderer: renderer)))

                let playedImages: [CGImage] =
                    (0..<stretch1.frameCount).compactMap { stretch1.frameImage(at: $0) }
                    + (0..<stretch2.frameCount).compactMap { stretch2.frameImage(at: $0) }
                #expect(playedImages.count == 60)
                var liveBytes = [UInt8](repeating: 0, count: texW * texH * 4)
                for (index, played) in playedImages.enumerated() {
                    clock += dt
                    liveMotion.advance(livePace.frame(state: .idle, after: dt, at: clock, reduced: false))
                    let cmd = try #require(
                        renderer.encode(
                            liveMotion, inkTone: livePace.inkTone, inkShadow: theme.inkShadow,
                            isDarkPaper: theme.isDark, into: livePass))
                    _ = perfCommitAndWait(cmd)
                    liveTex.getBytes(
                        &liveBytes, bytesPerRow: texW * 4,
                        from: MTLRegionMake2D(0, 0, texW, texH), mipmapLevel: 0)
                    let playedBytes = Self.bytes(of: played)
                    #expect(
                        playedBytes == liveBytes,
                        "mismatch theme=\(theme.finish) style=\(style.rawValue) frame=\(index)")
                }

                let resumeMotion = Self.makeMotion(for: style)
                var resumePace = livePace
                let resumeTime = stretch2.beginTime + 19.4 * dt
                let resumedClock = stretch2.restore(at: resumeTime, into: resumeMotion, pace: &resumePace)
                let nextLiveMotion = Self.makeMotion(for: style)
                nextLiveMotion.restore(from: startCheckpoint.motion)
                var nextLivePace = startCheckpoint.pace
                var refClock = startCheckpoint.clock
                for _ in 0..<(30 + 20) {
                    refClock += dt
                    nextLiveMotion.advance(nextLivePace.frame(state: .idle, after: dt, at: refClock, reduced: false))
                }
                #expect(abs(resumedClock - refClock) < 1e-9)
                let nextClock = resumedClock + dt
                resumeMotion.advance(resumePace.frame(state: .idle, after: dt, at: nextClock, reduced: false))
                nextLiveMotion.advance(nextLivePace.frame(state: .idle, after: dt, at: nextClock, reduced: false))
                let cmdA = try #require(
                    renderer.encode(
                        resumeMotion, inkTone: resumePace.inkTone, inkShadow: theme.inkShadow,
                        isDarkPaper: theme.isDark, into: livePass))
                _ = perfCommitAndWait(cmdA)
                var bytesA = [UInt8](repeating: 0, count: texW * texH * 4)
                liveTex.getBytes(
                    &bytesA, bytesPerRow: texW * 4, from: MTLRegionMake2D(0, 0, texW, texH), mipmapLevel: 0)

                let cmdB = try #require(
                    renderer.encode(
                        nextLiveMotion, inkTone: nextLivePace.inkTone, inkShadow: theme.inkShadow,
                        isDarkPaper: theme.isDark, into: livePass))
                _ = perfCommitAndWait(cmdB)
                var bytesB = [UInt8](repeating: 0, count: texW * texH * 4)
                liveTex.getBytes(
                    &bytesB, bytesPerRow: texW * 4, from: MTLRegionMake2D(0, 0, texW, texH), mipmapLevel: 0)
                #expect(bytesA == bytesB, "continuation mismatch theme=\(theme.finish) style=\(style.rawValue)")
            }
        }
    }

    private final class SpyMotion: WidgetMotion {
        private let inner: any WidgetMotion
        private(set) var advanceCount = 0
        private(set) var drawCount = 0

        init(_ inner: any WidgetMotion) { self.inner = inner }
        var shader: WidgetShader { inner.shader }
        var style: WidgetStyle { inner.style }
        var canvas: CGSize { inner.canvas }
        var fit: CGFloat { inner.fit }
        var uniforms: WidgetUniforms { inner.uniforms }
        var silhouette: CGPath { inner.silhouette }

        func advance(_ frame: WidgetMotionFrame) {
            advanceCount += 1
            inner.advance(frame)
        }

        func draw(with encoder: any MTLRenderCommandEncoder) {
            drawCount += 1
            inner.draw(with: encoder)
        }

        func draw(with encoder: any MTLRenderCommandEncoder, uniforms: WidgetUniforms, renderer: WidgetRenderer) {
            drawCount += 1
            inner.draw(with: encoder, uniforms: uniforms, renderer: renderer)
        }

        func snapshot() -> WidgetMotionSnapshot { inner.snapshot() }
        func restore(from snapshot: WidgetMotionSnapshot) { inner.restore(from: snapshot) }
    }

    private struct RecordedStretch: Sendable {
        let beginTime: CFTimeInterval
        let frameDuration: CFTimeInterval
        let rects: [CGRect]
        let framePixels: [[SIMD4<UInt8>]]

        func frameIndex(at now: CFTimeInterval) -> Int {
            guard !rects.isEmpty else { return 0 }
            let raw = Int(floor((now - beginTime) / frameDuration))
            return min(rects.count - 1, max(0, raw))
        }
    }

    private nonisolated static func cgImagePixels(_ image: CGImage) -> [SIMD4<UInt8>] {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return [] }
        let width = image.width
        let height = image.height
        let rowBytes = image.bytesPerRow
        return (0..<height).flatMap { row in
            let line = ptr.advanced(by: row * rowBytes)
            return (0..<width).map { col in
                let p = line.advanced(by: col * 4)
                return SIMD4<UInt8>(p[0], p[1], p[2], p[3])
            }
        }
    }

    private static func countDistinctMovingFrames(in view: WidgetMotionView, duration: Duration) async -> Int {
        let glimpses = await view.pictures(for: duration)
        guard let first = glimpses.first else { return 0 }
        var distinct = 1
        var previous = first
        for glimpse in glimpses.dropFirst() where glimpse.distance(to: previous) > 0 {
            distinct += 1
            previous = glimpse
        }
        return distinct
    }

    private static func matchesPresentedFrame(
        in view: WidgetMotionView,
        surfaceLayer: CALayer,
        record: RecordedStretch,
        indices: ClosedRange<Int>
    ) -> Bool {
        let presentedRect = surfaceLayer.presentation()?.contentsRect ?? surfaceLayer.contentsRect
        let presentedPixels = view.pixels
        guard !presentedPixels.isEmpty else { return false }
        for idx in indices where idx >= 0 && idx < record.rects.count {
            let expectedRect = record.rects[idx]
            let rectMatches =
                abs(presentedRect.origin.x - expectedRect.origin.x) < 1e-6
                && abs(presentedRect.origin.y - expectedRect.origin.y) < 1e-6
                && abs(presentedRect.size.width - expectedRect.size.width) < 1e-6
                && abs(presentedRect.size.height - expectedRect.size.height) < 1e-6
            if rectMatches && presentedPixels == record.framePixels[idx] {
                return true
            }
        }
        return false
    }

    @Test("idle playback stops CADisplayLink, keeps one spare IOSurface buffer, and survives occlusion and joins")
    func idlePlaybackCountsOcclusionAndJoins() async throws {
        actor StretchRecorder {
            var records: [RecordedStretch] = []
            func append(_ record: RecordedStretch) { records.append(record) }
            var count: Int { records.count }
            func activeRecord(at now: CFTimeInterval) -> RecordedStretch? {
                records.last(where: { now >= $0.beginTime }) ?? records.last
            }
        }

        let panel = ScreenedPanel(size: WidgetStyle.fluid.widgetSize)
        defer { panel.close() }
        let spy = SpyMotion(FluidMotion())
        let recorder = StretchRecorder()
        let policy = WidgetIdlePlaybackPolicy(
            firstStretchFrames: 12,
            rollingStretchFrames: 12,
            prefetchLead: 0.4,
            render: { spec in
                guard let built = await WidgetIdleStretchBuilder.render(spec) else { return nil }
                let rects = (0..<built.frameCount).map { built.contentsRect(for: $0) }
                let pixels = (0..<built.frameCount).compactMap { built.frameImage(at: $0).map(Self.cgImagePixels) }
                await recorder.append(
                    RecordedStretch(
                        beginTime: built.beginTime, frameDuration: built.frameDuration,
                        rects: rects, framePixels: pixels))
                return built
            }
        )
        let view = WidgetMotionView(
            frame: NSRect(origin: .zero, size: WidgetStyle.fluid.widgetSize),
            motion: spy, renderers: .shared, theme: WidgetTheme.forFinish(.glow), idlePolicy: policy)
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value

        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })
        #expect(view.frameRate == 12)
        #expect(view.surfaceBufferCount == 1)

        let stepsBefore = spy.advanceCount
        let drawsBefore = spy.drawCount
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(view.isPlayingIdleStretch)
        #expect(spy.advanceCount == stepsBefore)
        #expect(spy.drawCount == drawsBefore)
        #expect(view.surfaceBufferCount == 1)

        let surfaceLayer = try #require(view.layer?.sublayers?.first)
        let initialSurface = surfaceLayer.presentation()?.contents as AnyObject?
        #expect(
            await view.comesTo(within: .seconds(3)) {
                let current = surfaceLayer.presentation()?.contents as AnyObject?
                return current != nil && current !== initialSurface
            })
        #expect(await recorder.count >= 2)
        #expect(spy.advanceCount == stepsBefore)
        #expect(spy.drawCount == drawsBefore)

        for delayMs in [30, 110, 190, 270] {
            try? await Task.sleep(for: .milliseconds(delayMs))
            let t0 = CACurrentMediaTime()
            let record = try #require(await recorder.activeRecord(at: t0))
            let low = record.frameIndex(at: t0)
            let t1 = CACurrentMediaTime()
            let high = max(low, record.frameIndex(at: t1))
            #expect(
                Self.matchesPresentedFrame(in: view, surfaceLayer: surfaceLayer, record: record, indices: low...high))
        }
    }

    @Test("window move and leaving playback never blank the layer before the first live GPU frame")
    func windowMoveAndExitPreserveShownFrame() async throws {
        let panelA = ScreenedPanel(size: WidgetStyle.fluid.widgetSize)
        let panelB = ScreenedPanel(size: WidgetStyle.fluid.widgetSize)
        defer {
            panelA.close()
            panelB.close()
        }
        let host = NSView(frame: NSRect(origin: .zero, size: WidgetStyle.fluid.widgetSize))
        let policy = WidgetIdlePlaybackPolicy(firstStretchFrames: 12, rollingStretchFrames: 24)
        let view = WidgetMotionView(
            frame: NSRect(origin: .zero, size: WidgetStyle.fluid.widgetSize),
            motion: FluidMotion(), renderers: .shared, theme: WidgetTheme.forFinish(.glow), idlePolicy: policy)
        view.reduceMotion(false)
        host.addSubview(view)
        panelA.contentView = host
        await view.preparation?.value

        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })
        let surfaceLayer = try #require(view.layer?.sublayers?.first)

        panelB.contentView = host
        #expect(surfaceLayer.contents != nil)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)

        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })
        let allocsBeforeExit = view.surfaceAllocationCount
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -20 }))
        #expect(view.isPlayingIdleStretch == false)
        #expect(view.surfaceAllocationCount == allocsBeforeExit)
        #expect(surfaceLayer.contents != nil)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)
        #expect(await view.comesToShow(WidgetAnimationPalette.recording))
    }

    @Test("cover, hide, screen sleep, pause, Reduce Motion, and rapid toggles stop compositing and drop stale builds")
    func allExitsAndRapidToggles() async throws {
        actor DelayGate {
            var delayMs = 0
            func setDelay(_ ms: Int) { delayMs = ms }
            func current() -> Int { delayMs }
        }

        let panel = ScreenedPanel(size: WidgetStyle.ember.widgetSize)
        defer { panel.close() }
        let gate = DelayGate()
        let policy = WidgetIdlePlaybackPolicy(
            firstStretchFrames: 12,
            rollingStretchFrames: 24,
            render: { spec in
                let ms = await gate.current()
                if ms > 0 { try? await Task.sleep(for: .milliseconds(ms)) }
                return await WidgetIdleStretchBuilder.render(spec)
            }
        )
        let view = WidgetMotionView(
            frame: NSRect(origin: .zero, size: WidgetStyle.ember.widgetSize),
            motion: EmberMotion(), renderers: .shared, theme: WidgetTheme.forFinish(.glow), idlePolicy: policy)
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        let surfaceLayer = try #require(view.layer?.sublayers?.first)

        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })
        panel.isOnScreen = false
        #expect(view.isPlayingIdleStretch == false)
        #expect(view.frameRate == 0)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)
        panel.isOnScreen = true
        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })

        view.isHidden = true
        #expect(view.isPlayingIdleStretch == false)
        #expect(view.frameRate == 0)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)
        view.isHidden = false
        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })

        _ = view.perform(NSSelectorFromString("screensDidSleep"))
        #expect(view.isPlayingIdleStretch == false)
        #expect(view.frameRate == 0)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)
        _ = view.perform(NSSelectorFromString("screensDidWake"))
        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })

        view.reduceMotion(true)
        #expect(view.isPlayingIdleStretch == false)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)
        view.reduceMotion(false)
        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })

        view.update(WidgetAnimationInput(state: .paused))
        #expect(view.isPlayingIdleStretch == false)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)
        view.update(WidgetAnimationInput(state: .idle))
        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })

        view.setTheme(WidgetTheme.resolved(colors: .lilac, isDark: false))
        #expect(view.isPlayingIdleStretch == false)
        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })

        await gate.setDelay(150)
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -24 }))
        view.update(WidgetAnimationInput(state: .idle))
        try? await Task.sleep(for: .milliseconds(650))
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -18 }))
        try? await Task.sleep(for: .milliseconds(250))
        #expect(view.isPlayingIdleStretch == false)
        #expect(surfaceLayer.animationKeys()?.isEmpty != false)
    }

    @Test("failed or late stretch builds and main-thread stalls fall back to live clock without freezing")
    func fallbackOnFailedBuildAndMainThreadStall() async throws {
        actor BuildMode {
            var failBuilds = true
            var attempts = 0
            func recordAndShouldFail() -> Bool {
                attempts += 1
                return failBuilds
            }
            func allowBuilds() { failBuilds = false }
        }

        let panel = ScreenedPanel(size: WidgetStyle.fluid.widgetSize)
        defer { panel.close() }
        let spy = SpyMotion(FluidMotion())
        let mode = BuildMode()
        let policy = WidgetIdlePlaybackPolicy(
            firstStretchFrames: 12,
            rollingStretchFrames: 12,
            prefetchLead: 0.2,
            render: { spec in
                if await mode.recordAndShouldFail() { return nil }
                return await WidgetIdleStretchBuilder.render(spec)
            }
        )
        let view = WidgetMotionView(
            frame: NSRect(origin: .zero, size: WidgetStyle.fluid.widgetSize),
            motion: spy, renderers: .shared, theme: WidgetTheme.forFinish(.glow), idlePolicy: policy)
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value

        for _ in 0..<150 where await mode.attempts == 0 {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(await mode.attempts >= 1)
        #expect(view.isPlayingIdleStretch == false)
        #expect(view.frameRate == 12)
        let beforeSteps = spy.advanceCount
        try? await Task.sleep(for: .milliseconds(250))
        #expect(spy.advanceCount > beforeSteps)

        await mode.allowBuilds()
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -24 }))
        view.update(WidgetAnimationInput(state: .idle))
        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })

        usleep(2_000_000)
        let distinctFrames = await Self.countDistinctMovingFrames(in: view, duration: .milliseconds(700))
        #expect(distinctFrames >= 3)
        #expect(view.frameRate == 12)
    }

    @Test("late or failed stretch builds retry with backoff and return to playback under full CPU load")
    func lateBuildRetriesAndRecoversUnderFullCPULoad() async throws {
        actor BuildTracker {
            var attempts = 0
            var active = 0
            var maxConcurrent = 0

            func begin() -> Int {
                attempts += 1
                active += 1
                if active > maxConcurrent { maxConcurrent = active }
                return attempts
            }

            func end() {
                active -= 1
            }
        }

        let panel = ScreenedPanel(size: WidgetStyle.ember.widgetSize)
        defer { panel.close() }
        let tracker = BuildTracker()
        let policy = WidgetIdlePlaybackPolicy(
            firstStretchFrames: 12,
            rollingStretchFrames: 24,
            render: { spec in
                let attempt = await tracker.begin()
                defer { Task { await tracker.end() } }
                if attempt == 1 {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                return await WidgetIdleStretchBuilder.render(spec)
            }
        )
        let view = WidgetMotionView(
            frame: NSRect(origin: .zero, size: WidgetStyle.ember.widgetSize),
            motion: EmberMotion(), renderers: .shared, theme: WidgetTheme.forFinish(.glow), idlePolicy: policy)
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value

        #expect(await view.comesTo(within: .seconds(8)) { view.isPlayingIdleStretch })
        #expect(await tracker.attempts >= 2)
        #expect(await tracker.maxConcurrent == 1)

        var backoff = WidgetIdleRetryBackoff(baseDelay: 5, maxDelay: 60)
        #expect(backoff.canAttempt(at: 100))
        #expect(backoff.recordFailure(at: 100) == 5)
        #expect(backoff.canAttempt(at: 104.9) == false)
        #expect(backoff.canAttempt(at: 105.0))
        #expect(backoff.recordFailure(at: 105) == 10)
        #expect(backoff.recordFailure(at: 115) == 20)
        #expect(backoff.recordFailure(at: 135) == 40)
        #expect(backoff.recordFailure(at: 175) == 60)
        #expect(backoff.recordFailure(at: 235) == 60)
        backoff.reset()
        #expect(backoff.canAttempt(at: 0))

        let cores = ProcessInfo.processInfo.activeProcessorCount
        let burners = (0..<cores).map { _ in
            Task.detached(priority: .userInitiated) {
                var acc: UInt64 = 1
                while !Task.isCancelled {
                    for _ in 0..<20_000 {
                        acc = acc &* 6_364_136_223_846_793_005 &+ 1
                    }
                    await Task.yield()
                }
                _ = acc
            }
        }
        defer { for burner in burners { burner.cancel() } }

        let loadedPanel = ScreenedPanel(size: WidgetStyle.ember.widgetSize)
        defer { loadedPanel.close() }
        let loadedPolicy = WidgetIdlePlaybackPolicy(firstStretchFrames: 24, rollingStretchFrames: 24)
        let loadedView = WidgetMotionView(
            frame: NSRect(origin: .zero, size: WidgetStyle.ember.widgetSize),
            motion: EmberMotion(), renderers: .shared, theme: WidgetTheme.forFinish(.glow), idlePolicy: loadedPolicy)
        loadedView.reduceMotion(false)
        loadedPanel.contentView?.addSubview(loadedView)
        await loadedView.preparation?.value

        #expect(await loadedView.comesTo(within: .seconds(12)) { loadedView.isPlayingIdleStretch })
    }

    @Test("leaving playback before beginTime when no live frame arrived never leaves a squashed sprite sheet")
    func exitBeforeBeginTimeWithNoLiveFrameNeverSquashesSheet() async throws {
        let panel = ScreenedPanel(size: WidgetStyle.fluid.widgetSize)
        defer { panel.close() }
        actor LayerBox {
            var clear: (@MainActor @Sendable () -> Void)?
            func set(_ fn: @escaping @MainActor @Sendable () -> Void) { clear = fn }
            func run() async {
                if let clear { await clear() }
            }
        }
        let box = LayerBox()
        let policy = WidgetIdlePlaybackPolicy(
            firstStretchFrames: 24,
            rollingStretchFrames: 24,
            render: { spec in
                let built = await WidgetIdleStretchBuilder.render(spec)
                await box.run()
                return built
            }
        )
        let view = WidgetMotionView(
            frame: NSRect(origin: .zero, size: WidgetStyle.fluid.widgetSize),
            motion: FluidMotion(), renderers: .shared, theme: WidgetTheme.forFinish(.glow), idlePolicy: policy)
        view.reduceMotion(false)
        let surfaceLayer = try #require(view.layer?.sublayers?.first)
        await box.set {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surfaceLayer.contents = nil
            CATransaction.commit()
        }
        panel.contentView?.addSubview(view)
        await view.preparation?.value

        #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })
        let singleWidth = Int((view.motion.canvas.width * view.motion.fit * 2).rounded())
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -20 }))

        #expect(surfaceLayer.contents != nil)
        #expect(surfaceLayer.contentsRect == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(view.displayedPictureWidth == singleWidth)
    }

    @Test("EmberCaptionView stops its display link during screen sleep and resumes on wake")
    func emberCaptionStopsOnScreenSleep() {
        let panel = ScreenedPanel(size: EmberCaptionView.surfaceSize(isTimed: false))
        defer { panel.close() }
        let caption = EmberCaptionView(widgetTheme: WidgetTheme.resolved(colors: .dusk, isDark: true))
        panel.contentView?.addSubview(caption)
        caption.present(EmberCaptionView.Configuration(message: "Listening"), anchorX: 120)
        caption.setSignal(color: WidgetAnimationPalette.emberCapture, level: { -20 })
        #expect(caption.isAnimating)

        caption.handleScreensDidSleep()
        #expect(caption.isAnimating == false)

        caption.handleScreensDidWake()
        #expect(caption.isAnimating)
    }
}
