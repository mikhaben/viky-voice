import AppKit
import CoreGraphics
import Foundation
import Metal
import QuartzCore
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget idle and full-screen probes", .serialized, IsolatedSettings())
struct WidgetIdleAndFullScreenProbeTests {
    private nonisolated static var enabled: Bool {
        ProcessInfo.processInfo.environment["VIKY_PERF_EF"] == "1"
    }

    private func sampleCompositedWindowRate(panel: NSWindow, seconds: Double) async -> (
        rate: Double, nonBlank: Bool, maxFrameDiff: Int
    ) {
        guard let capture = PerfCGSBridge.windowListCreateImage else { return (0, false, 0) }
        let wid = UInt32(max(0, panel.windowNumber))
        let prevAlpha = panel.alphaValue
        panel.alphaValue = 0.25
        defer { panel.alphaValue = prevAlpha }
        try? await Task.sleep(for: .milliseconds(100))
        let ticks = Int(seconds * 45)
        var lastBytes: [UInt8]?
        var changes = 0
        var nonBlank = false
        var maxFrameDiff = 0
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for _ in 0..<ticks {
            if let img = capture(.null, CGWindowListOption.optionIncludingWindow.rawValue, wid, 1) {
                let px = perfCGImageBytes(img)
                if !nonBlank, px.contains(where: { $0 > 10 }) { nonBlank = true }
                if let prev = lastBytes, prev.count == px.count {
                    let d = perfPixelDiff(prev, px)
                    if d.maxCh >= 2 {
                        changes += 1
                        if d.maxCh > maxFrameDiff { maxFrameDiff = d.maxCh }
                        lastBytes = px
                    }
                } else {
                    lastBytes = px
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let elapsed = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- t0) / 1e9
        return (elapsed > 0 ? Double(changes) / elapsed : 0, nonBlank, maxFrameDiff)
    }

    @Test(.enabled(if: enabled))
    func probeE1_LiveIdleAndSoak() async throws {
        await perfEnsureAppLoop()
        let soakMode = ProcessInfo.processInfo.environment["VIKY_PERF_EF_SOAK"]
        let soakSec = Double(ProcessInfo.processInfo.environment["VIKY_PERF_EF_SOAK_SEC"] ?? "4") ?? 4.0
        let styleName = ProcessInfo.processInfo.environment["VIKY_PERF_STYLE"] ?? "pulse"
        let style = WidgetStyle(rawValue: styleName) ?? .fluid
        let themeName = ProcessInfo.processInfo.environment["VIKY_PERF_THEME"] ?? "folio"
        let appTheme: AppTheme = themeName == "prism" ? .prism : .folio

        let widget = try MountedWidget(style: style, theme: appTheme)
        widget.panel.orderFrontImperceptibly()
        defer { widget.tearDown() }
        let view = try #require(widget.views(of: WidgetMotionView.self).first)
        view.reduceMotion(false)
        await view.preparation?.value

        if let soakMode {
            if soakMode == "control" {
                view.update(WidgetAnimationInput(state: .paused))
                try? await Task.sleep(for: .milliseconds(700))
            } else {
                try? await Task.sleep(for: .milliseconds(1200))
            }
            print("SOAK_READY mode=\(soakMode) pid=\(getpid())")
            fflush(stdout)
            let s0 = PerfResourceSample.capture()
            try? await Task.sleep(for: .seconds(soakSec))
            let d = PerfResourceSample.capture().delta(since: s0)
            print(
                String(
                    format:
                        "soak_done mode=%@ style=%@ theme=%@ cpuPct=%.3f mInstr/s=%.2f intW/s=%.1f pkgW/s=%.1f csw/s=%.1f mach/s=%.1f fpMB=%.2f",
                    soakMode, style.rawValue, appTheme.rawValue, d.cpuPct, d.mInstrPerSec,
                    d.intWakeupsPerSec, d.pkgWakeupsPerSec, d.cswPerSec, d.machPerSec, d.footprintMB
                )
            )
            fflush(stdout)
            return
        }

        try? await Task.sleep(for: .milliseconds(1200))
        let comp = await sampleCompositedWindowRate(panel: widget.panel, seconds: 1.5)
        var cpus: [Double] = []
        var instrs: [Double] = []
        var intWs: [Double] = []
        var csws: [Double] = []
        var machs: [Double] = []
        var fpsMB: [Double] = []
        for _ in 0..<3 {
            let s0 = PerfResourceSample.capture()
            try? await Task.sleep(for: .milliseconds(1500))
            let d = PerfResourceSample.capture().delta(since: s0)
            cpus.append(d.cpuPct)
            instrs.append(d.mInstrPerSec)
            intWs.append(d.intWakeupsPerSec)
            csws.append(d.cswPerSec)
            machs.append(d.machPerSec)
            fpsMB.append(d.footprintMB)
        }
        print(
            String(
                format:
                    "idle_live style=%@ theme=%@ cpuPct=%.3f[%.3f..%.3f] mInstr/s=%.2f intW/s=%.1f csw/s=%.1f mach/s=%.1f fpMB=%.2f compRate=%.2f nonBlank=%@ maxDiff=%d",
                style.rawValue, appTheme.rawValue, perfMedian(cpus), cpus.min() ?? 0, cpus.max() ?? 0,
                perfMedian(instrs), perfMedian(intWs), perfMedian(csws), perfMedian(machs), perfMedian(fpsMB),
                comp.rate, String(comp.nonBlank), comp.maxFrameDiff
            )
        )
    }

    @Test(.enabled(if: enabled))
    func probeE2_RollingStretchSizing() async throws {
        await perfEnsureAppLoop()
        print("=== PROBE E2: BATCHED ROLLING STRETCH SIZING (10s, 20s, 30s @ 12 FPS) ===")
        let themes: [(name: String, theme: WidgetTheme)] = [
            ("folio", WidgetTheme.resolved(colors: .lilac, isDark: false)),
            ("prism", WidgetTheme.resolved(colors: .dusk, isDark: true)),
        ]
        for entry in themes {
            for style in WidgetStyle.allCases {
                let renderer = try await WidgetRendererCache.shared.renderer(
                    for: perfMakeMotion(for: style).shader, finish: entry.theme.finish)
                for seconds in [10, 20, 30] {
                    let count = seconds * 12
                    let motion = perfMakeMotion(for: style)
                    var pace = WidgetMotionPace(style: style, theme: entry.theme)
                    let input = WidgetAnimationInput(state: .idle)
                    let dt = 1.0 / 12.0
                    var clock = 0.0
                    for _ in 0..<24 {
                        clock += dt
                        motion.advance(pace.frame(input, after: dt, at: clock, reduced: false))
                    }
                    let texW = Int((motion.canvas.width * motion.fit * 2).rounded())
                    let texH = Int((motion.canvas.height * motion.fit * 2).rounded())
                    let desc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: WidgetRenderer.pixelFormat, width: texW, height: texH, mipmapped: false)
                    desc.usage = [.renderTarget]
                    desc.storageMode = .shared

                    let s0 = PerfResourceSample.capture()
                    var textures: [any MTLTexture] = []
                    textures.reserveCapacity(count)
                    guard let batchCmd = renderer.queue.makeCommandBuffer() else { continue }
                    for _ in 0..<count {
                        clock += dt
                        motion.advance(pace.frame(input, after: dt, at: clock, reduced: false))
                        guard let tex = renderer.device.makeTexture(descriptor: desc),
                            let enc = batchCmd.makeRenderCommandEncoder(descriptor: WidgetRenderer.pass(into: tex))
                        else { continue }
                        enc.setRenderPipelineState(renderer.pipeline)
                        var uniforms = motion.uniforms
                        let size = SIMD2(Float(texW), Float(texH))
                        let scale = min(size.x / Float(motion.canvas.width), size.y / Float(motion.canvas.height))
                        uniforms.viewport = SIMD4(size.x, size.y, scale, 0)
                        if renderer.finish == .ink {
                            let inkTone = pace.inkTone
                            uniforms.deep = inkTone.deep.uniform()
                            uniforms.body = inkTone.body.uniform()
                            uniforms.pale = inkTone.pale.uniform()
                            let shadowColor = entry.theme.isDark ? entry.theme.inkShadow : inkTone.deep
                            uniforms.shadow = SIMD4(
                                Float(shadowColor.red), Float(shadowColor.green), Float(shadowColor.blue),
                                entry.theme.isDark ? 1 : 0)
                        }
                        enc.setVertexBytes(&uniforms, length: MemoryLayout<WidgetUniforms>.stride, index: 0)
                        enc.setFragmentBytes(&uniforms, length: MemoryLayout<WidgetUniforms>.stride, index: 0)
                        motion.draw(with: enc, uniforms: uniforms, renderer: renderer)
                        enc.endEncoding()
                        textures.append(tex)
                    }
                    let (_, gpuUs) = perfCommitAndWait(batchCmd)
                    var images: [CGImage] = []
                    images.reserveCapacity(count)
                    var px = [UInt8](repeating: 0, count: texW * texH * 4)
                    for tex in textures {
                        tex.getBytes(
                            &px, bytesPerRow: texW * 4, from: MTLRegionMake2D(0, 0, texW, texH), mipmapLevel: 0)
                        if let img = perfMakeCGImage(pixels: px, width: texW, height: texH) { images.append(img) }
                    }
                    let d = PerfResourceSample.capture().delta(since: s0)
                    let memMB = Double(images.count * texW * texH * 4) / (1024 * 1024)
                    let amortCpuPct = (d.cpuMs / 1000.0) / Double(seconds) * 100.0
                    print(
                        String(
                            format:
                                "batch theme=%@ style=%@ sec=%d frames=%d wallMs=%.2f cpuMs=%.2f amortCpuPct=%.4f gpuMs=%.2f memMB=%.2f fpMB=%.2f",
                            entry.name, style.rawValue, seconds, images.count, d.wallSec * 1000,
                            d.cpuMs, amortCpuPct, gpuUs / 1000.0, memMB, d.footprintMB
                        )
                    )
                }
            }
        }
    }

    @Test(.enabled(if: enabled))
    func probeF_FullScreenCheckSplitAndCandidates() async throws {
        print("=== PROBE F: FULL-SCREEN CHECK SPLIT AND EQUIVALENCE ===")
        let runs = 60

        func bench(_ name: String, _ work: () -> Void) {
            var ms: [Double] = []
            var instrs: [Double] = []
            var machs: [Double] = []
            for _ in 0..<runs {
                let s0 = PerfResourceSample.capture()
                work()
                let d = PerfResourceSample.capture().delta(since: s0)
                ms.append(d.wallSec * 1000)
                instrs.append(Double(d.instructions))
                machs.append(Double(d.machSyscalls))
            }
            print(
                String(
                    format: "fs_bench name=%@ runs=%d medMs=%.4f p95Ms=%.4f maxMs=%.3f medInstr=%.0f medMach=%.1f",
                    name, runs, perfMedian(ms), perfPercentile(ms, 0.95), ms.max() ?? 0,
                    perfMedian(instrs), perfMedian(machs)
                )
            )
        }

        let mainCID = PerfCGSBridge.mainConnectionID?() ?? 0
        var cachedBounds: [String: CGRect] = [:]
        for screen in NSScreen.screens {
            guard
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                let id = FullScreenSpaces.displayID(number.uint32Value)
            else { continue }
            cachedBounds[id] = CGDisplayBounds(number.uint32Value)
        }

        bench("total_current_fullscreenDisplayIDs") {
            _ = perfLegacyFullscreenDisplayIDs()
        }
        bench("part_cg_window_list_copy_info") {
            _ = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        }
        bench("part_cgs_managed_spaces") {
            _ = PerfCGSBridge.copyManagedDisplaySpaces?(mainCID)
        }

        var lastFrontPID: pid_t = -1
        var cachedTargetCID: Int32 = 0
        func cgsFrontmostCachedCID(frontmostPID: pid_t, displayBounds: [String: CGRect]) -> Set<String> {
            guard let getPSN = PerfCGSBridge.getProcessForPID,
                let getConn = PerfCGSBridge.getConnectionIDForPSN,
                let getCount = PerfCGSBridge.getOnScreenWindowCount,
                let getList = PerfCGSBridge.getOnScreenWindowList,
                let getLevel = PerfCGSBridge.getWindowLevel,
                let getBounds = PerfCGSBridge.getWindowBounds
            else { return [] }
            if frontmostPID != lastFrontPID {
                var psn: (UInt32, UInt32) = (0, 0)
                var targetCID: Int32 = 0
                let gotPSN = withUnsafeMutableBytes(of: &psn) { getPSN(frontmostPID, $0.baseAddress!) } == noErr
                let gotConn =
                    gotPSN && withUnsafeBytes(of: &psn) { getConn(mainCID, $0.baseAddress!, &targetCID) } == 0
                cachedTargetCID = gotConn ? targetCID : 0
                lastFrontPID = frontmostPID
            }
            guard cachedTargetCID != 0 else { return [] }
            var count: Int32 = 0
            guard getCount(mainCID, cachedTargetCID, &count) == 0, count > 0 else { return [] }
            var list = [UInt32](repeating: 0, count: Int(count))
            var outCount: Int32 = 0
            guard getList(mainCID, cachedTargetCID, count, &list, &outCount) == 0, outCount > 0 else { return [] }
            var out: Set<String> = []
            for idx in 0..<Int(min(outCount, count)) {
                let wid = list[idx]
                var level: Int32 = -1
                guard getLevel(mainCID, wid, &level) == 0, level == 0 else { continue }
                var rect = CGRect.zero
                guard getBounds(mainCID, wid, &rect) == 0 else { continue }
                for (id, bounds) in displayBounds where rect.contains(bounds) { out.insert(id) }
            }
            return out
        }

        if let mainScreen = NSScreen.main ?? NSScreen.screens.first {
            let syntheticFS = NSWindow(
                contentRect: mainScreen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            syntheticFS.level = .normal
            syntheticFS.animationBehavior = .none
            syntheticFS.alphaValue = 0.01
            syntheticFS.ignoresMouseEvents = true
            syntheticFS.isReleasedWhenClosed = false
            syntheticFS.orderBack(nil)
            syntheticFS.setFrame(mainScreen.frame, display: false)
            try? await Task.sleep(for: .milliseconds(80))
            let myPID = getpid()
            let posBoxes = FullScreenSpaces.completeFrontmostWindows(for: myPID)
            let posBase = FullScreenSpaces.borderlessDisplayIDs(for: posBoxes, displayBounds: cachedBounds)
            let posCand4 = cgsFrontmostCachedCID(frontmostPID: myPID, displayBounds: cachedBounds)
            syntheticFS.orderOut(nil)
            syntheticFS.close()
            print("fs_pos_equiv baseline=\(posBase) cand4=\(posCand4) match=\(posBase == posCand4 && !posBase.isEmpty)")
        }

        bench("cand4_cgs_frontmost_windows_cached_cid") {
            if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                _ = cgsFrontmostCachedCID(frontmostPID: pid, displayBounds: cachedBounds)
            }
        }

        let monitor = FullScreenSpaces.Monitor()
        _ = monitor.fullscreenDisplayIDs(reason: .notification, displayBounds: cachedBounds)
        bench("prod_monitor_timer_tick_with_spaces") {
            _ = monitor.fullscreenDisplayIDs(reason: .timer, displayBounds: cachedBounds)
        }
    }

    @Test(.enabled(if: enabled))
    func probeE3_ProductionRollingSoakAndHotkey() async throws {
        await perfEnsureAppLoop()
        print("=== PROBE E3: PRODUCTION ROLLING SOAK (OPUS #8, #9) & 30s IDLE HOTKEY (OPUS #6) ===")

        for (label, style, theme) in [
            ("folio.pulse", WidgetStyle.fluid, AppTheme.folio),
            ("prism.voiceWave", WidgetStyle.voiceWave, AppTheme.prism),
        ] {
            let widget = try MountedWidget(style: style, theme: theme)
            widget.panel.orderFrontImperceptibly()
            let view = try #require(widget.views(of: WidgetMotionView.self).first)
            view.reduceMotion(false)
            await view.preparation?.value
            #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })
            try? await Task.sleep(for: .milliseconds(300))

            let surfaceLayer = try #require(view.layer?.sublayers?.first)
            let initialSheet = surfaceLayer.presentation()?.contents as AnyObject?
            let s0 = PerfResourceSample.capture()
            try? await Task.sleep(for: .seconds(24))
            let d = PerfResourceSample.capture().delta(since: s0)
            let endSheet = surfaceLayer.presentation()?.contents as AnyObject?
            let sheetSwapped = initialSheet != nil && endSheet != nil && initialSheet !== endSheet
            var peakInfo = rusage_info_v6()
            _ = withUnsafeMutablePointer(to: &peakInfo) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
                }
            }
            let lifetimePeakMB = Double(peakInfo.ri_lifetime_max_phys_footprint) / (1024 * 1024)
            print(
                String(
                    format:
                        "rolling_soak label=%@ wallSec=%.2f swapped=%@ bufs=%d cpuPct=%.3f mInstr/s=%.2f intW/s=%.1f pkgW/s=%.1f csw/s=%.1f mach/s=%.1f fpStartMB=%.2f fpEndMB=%.2f fpLifetimeMaxMB=%.2f",
                    label, d.wallSec, String(sheetSwapped), view.surfaceBufferCount,
                    d.cpuPct, d.mInstrPerSec, d.intWakeupsPerSec,
                    d.pkgWakeupsPerSec, d.cswPerSec, d.machPerSec,
                    Double(s0.physFootprint) / (1024 * 1024), d.footprintMB, lifetimePeakMB
                )
            )
            widget.tearDown()
        }

        for style in WidgetStyle.allCases {
            for mode in ["live_baseline", "rolling_30s"] {
                let panel = ScreenedPanel(size: style.widgetSize)
                panel.orderFrontImperceptibly()
                let policy =
                    mode == "live_baseline"
                    ? WidgetIdlePlaybackPolicy(firstStretchFrames: 0, rollingStretchFrames: 0)
                    : WidgetIdlePlaybackPolicy.standard
                let view = WidgetMotionView(
                    frame: NSRect(origin: .zero, size: style.widgetSize),
                    motion: perfMakeMotion(for: style), renderers: .shared,
                    theme: WidgetTheme.resolved(colors: .lilac, isDark: false), idlePolicy: policy)
                view.reduceMotion(false)
                panel.contentView?.addSubview(view)
                await view.preparation?.value
                if mode == "rolling_30s" {
                    #expect(await view.comesTo(within: .seconds(3)) { view.isPlayingIdleStretch })
                    try? await Task.sleep(for: .seconds(30))
                    #expect(view.isPlayingIdleStretch)
                } else {
                    try? await Task.sleep(for: .seconds(2))
                }

                let fpBeforeMB = Double(PerfResourceSample.capture().physFootprint) / (1024 * 1024)
                let surfaceLayer = try #require(view.layer?.sublayers?.first)
                let initialContents = surfaceLayer.contents as AnyObject?
                let allocsBefore = view.surfaceAllocationCount
                let bufsBefore = view.surfaceBufferCount
                let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                view.update(WidgetAnimationInput(state: .recording, levelProvider: { -20 }))
                let submitOnlyMs = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- t0) / 1e6
                CATransaction.flush()
                let submitWithCommitMs = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- t0) / 1e6
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(50))
                while ContinuousClock.now < deadline {
                    if let current = surfaceLayer.contents as AnyObject?,
                        current is IOSurface,
                        current !== initialContents
                    {
                        break
                    }
                    try? await Task.sleep(for: .microseconds(100))
                }
                let firstLiveSurfaceMs = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- t0) / 1e6
                let allocDelta = view.surfaceAllocationCount - allocsBefore
                print(
                    String(
                        format:
                            "hotkey mode=%@ style=%@ bufs=%d allocDelta=%d fpMB=%.2f submitOnlyMs=%.3f submitWithCommitMs=%.3f firstLiveSurfaceMs=%.3f hasIOSurface=%@",
                        mode, style.rawValue, bufsBefore, allocDelta, fpBeforeMB,
                        submitOnlyMs, submitWithCommitMs, firstLiveSurfaceMs,
                        String(surfaceLayer.contents is IOSurface)
                    )
                )
                panel.close()
            }
        }
    }
}
