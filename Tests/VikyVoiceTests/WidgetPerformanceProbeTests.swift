import AppKit
import Darwin
import Foundation
import IOSurface
import Metal
import QuartzCore
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Widget performance probes", .serialized, IsolatedSettings())
struct WidgetPerformanceProbeTests {
    private nonisolated static var enabled: Bool {
        ProcessInfo.processInfo.environment["VIKY_PERF_WIDGET"] == "1"
    }

    @Test(.enabled(if: enabled))
    func probe1PerFrameCPU_GPU_Geometry_IdleDiff() async throws {
        let themes: [(name: String, theme: WidgetTheme)] = [
            ("folio-light", WidgetTheme.resolved(colors: .lilac, isDark: false)),
            ("prism-dark", WidgetTheme.resolved(colors: .dusk, isDark: true)),
        ]

        print("=== PROBE 1A: SHADER COMPILE COST ===")
        for entry in themes {
            let freshCache = WidgetRendererCache(makeDevice: MTLCreateSystemDefaultDevice)
            let before = PerfResourceSample.capture()
            for style in WidgetStyle.allCases {
                let motion = perfMakeMotion(for: style)
                let t0 = PerfResourceSample.capture()
                _ = try await freshCache.renderer(for: motion.shader, finish: entry.theme.finish)
                let dt = PerfResourceSample.capture().delta(since: t0)
                print(
                    String(
                        format: "compile theme=%@ style=%@ wallMs=%.2f cpuMs=%.2f mInstr=%.2f fpDeltaMB=%.2f fpMB=%.2f",
                        entry.name, style.rawValue, dt.wallSec * 1000, dt.cpuMs, Double(dt.instructions) / 1e6,
                        dt.footprintDeltaMB, dt.footprintMB
                    )
                )
            }
            let total = PerfResourceSample.capture().delta(since: before)
            print(
                String(
                    format: "compile_total theme=%@ wallMs=%.2f cpuMs=%.2f mInstr=%.2f fpDeltaMB=%.2f",
                    entry.name, total.wallSec * 1000, total.cpuMs, Double(total.instructions) / 1e6,
                    total.footprintDeltaMB
                )
            )
        }

        print("=== PROBE 1B: DRAWABLE GEOMETRY & GPU/ENCODE PER FRAME ===")
        for entry in themes {
            for style in WidgetStyle.allCases {
                let motion = perfMakeMotion(for: style)
                let renderer = try await WidgetRendererCache.shared.renderer(
                    for: motion.shader, finish: entry.theme.finish)
                let scale: CGFloat = 2
                let widget = style.widgetSize
                let zoom = motion.fit
                let texW = Int((motion.canvas.width * zoom * scale).rounded())
                let texH = Int((motion.canvas.height * zoom * scale).rounded())
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: WidgetRenderer.pixelFormat, width: texW, height: texH, mipmapped: false)
                desc.usage = .renderTarget
                desc.storageMode = .shared
                let texture = try #require(renderer.device.makeTexture(descriptor: desc))
                let pass = WidgetRenderer.pass(into: texture)

                let states: [(name: String, input: WidgetAnimationInput, dt: Double)] = [
                    ("idle", WidgetAnimationInput(state: .idle), 1.0 / 12.0),
                    ("rec-quiet", WidgetAnimationInput(state: .recording, levelProvider: { -48 }), 1.0 / 30.0),
                    ("rec-loud", WidgetAnimationInput(state: .recording, levelProvider: { -14 }), 1.0 / 60.0),
                    ("processing", WidgetAnimationInput(state: .processing), 1.0 / 30.0),
                    ("speaking", WidgetAnimationInput(state: .speaking, levelProvider: { 0.72 }), 1.0 / 30.0),
                    ("cancelled", WidgetAnimationInput(state: .cancelled), 1.0 / 60.0),
                ]

                for st in states {
                    var pace = WidgetMotionPace(style: style, theme: entry.theme)
                    var clock = 0.0
                    pace.enter(st.input.state, at: clock)
                    for _ in 0..<24 {
                        clock += st.dt
                        motion.advance(pace.frame(st.input, after: st.dt, at: clock, reduced: false))
                    }

                    var advUsRuns: [Double] = []
                    var advInstrRuns: [Double] = []
                    let advFrames = 400
                    for _ in 0..<3 {
                        let s0 = PerfResourceSample.capture()
                        for _ in 0..<advFrames {
                            clock += st.dt
                            motion.advance(pace.frame(st.input, after: st.dt, at: clock, reduced: false))
                        }
                        let d = PerfResourceSample.capture().delta(since: s0)
                        advUsRuns.append(d.wallSec * 1e6 / Double(advFrames))
                        advInstrRuns.append(Double(d.instructions) / Double(advFrames))
                    }

                    if st.name == "idle" || st.name == "rec-loud" {
                        let gpuFrames = 120
                        var gpuUs: [Double] = []
                        var encUs: [Double] = []
                        gpuUs.reserveCapacity(gpuFrames)
                        encUs.reserveCapacity(gpuFrames)
                        let encStart = PerfResourceSample.capture()
                        for _ in 0..<gpuFrames {
                            clock += st.dt
                            motion.advance(pace.frame(st.input, after: st.dt, at: clock, reduced: false))
                            let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                            let cmd = try #require(
                                renderer.encode(
                                    motion, inkTone: pace.inkTone, inkShadow: entry.theme.inkShadow,
                                    isDarkPaper: entry.theme.isDark, into: pass))
                            let tEnc = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                            let (commitUs, gpu) = perfCommitAndWait(cmd)
                            encUs.append(Double(tEnc - t0) / 1000.0 + commitUs)
                            if gpu > 0 { gpuUs.append(gpu) }
                        }
                        let encDelta = PerfResourceSample.capture().delta(since: encStart)

                        var px = [UInt8](repeating: 0, count: texW * texH * 4)
                        texture.getBytes(
                            &px, bytesPerRow: texW * 4, from: MTLRegionMake2D(0, 0, texW, texH), mipmapLevel: 0)
                        var nonZero = 0
                        var minX = texW
                        var maxX = -1
                        var minY = texH
                        var maxY = -1
                        for y in 0..<texH {
                            for x in 0..<texW {
                                let a = px[(y * texW + x) * 4 + 3]
                                if a > 0 {
                                    nonZero += 1
                                    if x < minX { minX = x }
                                    if x > maxX { maxX = x }
                                    if y < minY { minY = y }
                                    if y > maxY { maxY = y }
                                }
                            }
                        }
                        let bboxW = maxX >= minX ? maxX - minX + 1 : 0
                        let bboxH = maxY >= minY ? maxY - minY + 1 : 0
                        let totalPx = texW * texH
                        let widgetPx = Int((widget.width * scale).rounded()) * Int((widget.height * scale).rounded())
                        print(
                            String(
                                format:
                                    "frame theme=%@ style=%@ state=%@ tex=%dx%d(%dpx) widgetPx=%d visPx=%d(%.1f%%) bbox=%dx%d(%.1f%%) advUs=%.2f[%.2f..%.2f] advInstr=%.0f encUs=%.2f gpuMedUs=%.2f gpuP95Us=%.2f totInstr=%.0f",
                                entry.name, style.rawValue, st.name, texW, texH, totalPx, widgetPx, nonZero,
                                Double(nonZero) * 100 / Double(max(1, totalPx)), bboxW, bboxH,
                                Double(bboxW * bboxH) * 100 / Double(max(1, totalPx)),
                                perfMedian(advUsRuns), advUsRuns.min() ?? 0, advUsRuns.max() ?? 0,
                                perfMedian(advInstrRuns), perfMedian(encUs), perfMedian(gpuUs),
                                perfPercentile(gpuUs, 0.95),
                                Double(encDelta.instructions) / Double(gpuFrames)
                            )
                        )
                    } else {
                        print(
                            String(
                                format: "advance theme=%@ style=%@ state=%@ advUs=%.2f[%.2f..%.2f] advInstr=%.0f",
                                entry.name, style.rawValue, st.name, perfMedian(advUsRuns), advUsRuns.min() ?? 0,
                                advUsRuns.max() ?? 0, perfMedian(advInstrRuns)
                            )
                        )
                    }
                }

                let idleMotion = perfMakeMotion(for: style)
                var idlePace = WidgetMotionPace(style: style, theme: entry.theme)
                let idleInput = WidgetAnimationInput(state: .idle)
                var t = 0.0
                for _ in 0..<24 {
                    t += 1.0 / 12.0
                    idleMotion.advance(idlePace.frame(idleInput, after: 1.0 / 12.0, at: t, reduced: false))
                }
                var frames: [[UInt8]] = []
                for _ in 0..<49 {
                    t += 1.0 / 12.0
                    idleMotion.advance(idlePace.frame(idleInput, after: 1.0 / 12.0, at: t, reduced: false))
                    let cmd = try #require(
                        renderer.encode(
                            idleMotion, inkTone: idlePace.inkTone, inkShadow: entry.theme.inkShadow,
                            isDarkPaper: entry.theme.isDark, into: pass))
                    _ = perfCommitAndWait(cmd)
                    var px = [UInt8](repeating: 0, count: texW * texH * 4)
                    texture.getBytes(
                        &px, bytesPerRow: texW * 4, from: MTLRegionMake2D(0, 0, texW, texH), mipmapLevel: 0)
                    frames.append(px)
                }
                for strideStep in [1, 2, 3, 4, 6, 12] {
                    let fps = 12.0 / Double(strideStep)
                    var maxDeltas: [Double] = []
                    var meanVisDeltas: [Double] = []
                    var pctGe2: [Double] = []
                    var pctGe4: [Double] = []
                    var pctGe8: [Double] = []
                    var idx = strideStep
                    while idx < frames.count {
                        let a = frames[idx - strideStep]
                        let b = frames[idx]
                        var maxD = 0
                        var sumD = 0
                        var visCount = 0
                        var ge2 = 0
                        var ge4 = 0
                        var ge8 = 0
                        for p in stride(from: 0, to: a.count, by: 4) {
                            let aAlpha = a[p + 3]
                            let bAlpha = b[p + 3]
                            if aAlpha == 0 && bAlpha == 0 { continue }
                            visCount += 1
                            let d0 = abs(Int(a[p]) - Int(b[p]))
                            let d1 = abs(Int(a[p + 1]) - Int(b[p + 1]))
                            let d2 = abs(Int(a[p + 2]) - Int(b[p + 2]))
                            let d3 = abs(Int(a[p + 3]) - Int(b[p + 3]))
                            let md = max(max(d0, d1), max(d2, d3))
                            if md > maxD { maxD = md }
                            sumD += d0 + d1 + d2 + d3
                            if md >= 2 { ge2 += 1 }
                            if md >= 4 { ge4 += 1 }
                            if md >= 8 { ge8 += 1 }
                        }
                        maxDeltas.append(Double(maxD))
                        meanVisDeltas.append(Double(sumD) / Double(max(1, visCount * 4)))
                        pctGe2.append(Double(ge2) * 100 / Double(max(1, visCount)))
                        pctGe4.append(Double(ge4) * 100 / Double(max(1, visCount)))
                        pctGe8.append(Double(ge8) * 100 / Double(max(1, visCount)))
                        idx += strideStep
                    }
                    print(
                        String(
                            format:
                                "idlediff theme=%@ style=%@ fps=%.1f maxChMed=%.1f maxChMax=%.0f meanVis=%.3f ge2=%.1f%% ge4=%.1f%% ge8=%.1f%%",
                            entry.name, style.rawValue, fps, perfMedian(maxDeltas), maxDeltas.max() ?? 0,
                            perfMedian(meanVisDeltas), perfMedian(pctGe2), perfMedian(pctGe4), perfMedian(pctGe8)
                        )
                    )
                }
            }
        }
    }

    @Test(.enabled(if: enabled))
    func probe2LiveDisplayLinkStates() async throws {
        await perfEnsureAppLoop()
        print("=== PROBE 2A: LIVE CADISPLAYLINK STATES (APPKIT LOOP, REAL METAL) ===")

        func measureView(
            label: String,
            view: WidgetMotionView?,
            rootLayer: CALayer?,
            duration: Duration = .milliseconds(1000)
        ) async {
            var swaps = 0
            let surfaceLayer = view?.layer?.sublayers?.first
            let obs = surfaceLayer?.observe(\.contents) { _, _ in
                MainActor.assumeIsolated { swaps += 1 }
            }
            let start = PerfResourceSample.capture()
            try? await Task.sleep(for: duration)
            let delta = PerfResourceSample.capture().delta(since: start)
            obs?.invalidate()
            let layers = perfCountLayers(in: rootLayer)
            let fps = delta.wallSec > 0 ? Double(swaps) / delta.wallSec : 0
            print(
                String(
                    format:
                        "live state=%@ fps=%.1f targetRate=%.0f cpuPct=%.2f mInstr/s=%.2f pkgW/s=%.1f intW/s=%.1f csw/s=%.1f mach/s=%.1f layers=%d fpMB=%.2f",
                    label, fps, view?.frameRate ?? 0, delta.cpuPct, delta.mInstrPerSec,
                    delta.pkgWakeupsPerSec, delta.intWakeupsPerSec, delta.cswPerSec, delta.machPerSec,
                    layers, delta.footprintMB
                )
            )
        }

        await measureView(label: "widget-off", view: nil, rootLayer: nil)

        let themeEntries: [(name: String, theme: WidgetTheme)] = [
            ("folio", WidgetTheme.resolved(colors: .lilac, isDark: false)),
            ("prism", WidgetTheme.resolved(colors: .dusk, isDark: true)),
        ]

        for entry in themeEntries {
            for style in WidgetStyle.allCases {
                let panel = ScreenedPanel(size: style.widgetSize)
                let view = style.makeView(theme: entry.theme)
                view.reduceMotion(false)
                panel.contentView?.addSubview(view)
                await view.preparation?.value
                try? await Task.sleep(for: .milliseconds(1100))
                await measureView(
                    label: "idle.\(entry.name).\(style.rawValue)",
                    view: view, rootLayer: panel.contentView?.layer)

                if style == .fluid && entry.name == "folio" {
                    let fs = WidgetFullScreenVisibility(panel: panel)
                    fs.refresh(overFullScreen: false)
                    try? await Task.sleep(for: .milliseconds(250))
                    await measureView(
                        label: "idle.folio.pulse+fsPoll500ms",
                        view: view, rootLayer: panel.contentView?.layer)
                    fs.refresh(overFullScreen: true)

                    panel.isOnScreen = false
                    try? await Task.sleep(for: .milliseconds(150))
                    await measureView(
                        label: "covered.folio.pulse",
                        view: view, rootLayer: panel.contentView?.layer)
                    panel.isOnScreen = true
                    try? await Task.sleep(for: .milliseconds(200))

                    view.isHidden = true
                    try? await Task.sleep(for: .milliseconds(150))
                    await measureView(
                        label: "hidden.folio.pulse",
                        view: view, rootLayer: panel.contentView?.layer)
                    view.isHidden = false
                    try? await Task.sleep(for: .milliseconds(200))

                    _ = view.perform(NSSelectorFromString("screensDidSleep"))
                    try? await Task.sleep(for: .milliseconds(150))
                    await measureView(
                        label: "screensAsleep.folio.pulse",
                        view: view, rootLayer: panel.contentView?.layer)
                    _ = view.perform(NSSelectorFromString("screensDidWake"))
                    try? await Task.sleep(for: .milliseconds(200))

                    view.reduceMotion(true)
                    try? await Task.sleep(for: .milliseconds(650))
                    await measureView(
                        label: "reducedMotion.folio.pulse",
                        view: view, rootLayer: panel.contentView?.layer)
                    view.reduceMotion(false)

                    view.update(WidgetAnimationInput(state: .paused))
                    try? await Task.sleep(for: .milliseconds(650))
                    await measureView(
                        label: "paused.folio.pulse",
                        view: view, rootLayer: panel.contentView?.layer)
                }

                view.update(WidgetAnimationInput(state: .recording, levelProvider: { -48 }))
                try? await Task.sleep(for: .milliseconds(650))
                await measureView(
                    label: "recQuiet.\(entry.name).\(style.rawValue)",
                    view: view, rootLayer: panel.contentView?.layer, duration: .milliseconds(500))

                var phase = 0
                view.update(
                    WidgetAnimationInput(
                        state: .recording,
                        levelProvider: {
                            phase += 1
                            return (phase % 10) < 3 ? -10 : -34
                        }))
                try? await Task.sleep(for: .milliseconds(650))
                await measureView(
                    label: "recLoud.\(entry.name).\(style.rawValue)",
                    view: view, rootLayer: panel.contentView?.layer, duration: .milliseconds(500))

                view.update(WidgetAnimationInput(state: .processing))
                try? await Task.sleep(for: .milliseconds(650))
                await measureView(
                    label: "processing.\(entry.name).\(style.rawValue)",
                    view: view, rootLayer: panel.contentView?.layer, duration: .milliseconds(500))

                view.update(WidgetAnimationInput(state: .speaking, levelProvider: { 0.65 }))
                try? await Task.sleep(for: .milliseconds(650))
                await measureView(
                    label: "speaking.\(entry.name).\(style.rawValue)",
                    view: view, rootLayer: panel.contentView?.layer, duration: .milliseconds(500))

                panel.close()
            }
        }

        print("=== PROBE 2B: CARDS, CAPTION, AND FULL CHROME WIDGETPANEL ===")
        for theme in [AppTheme.folio, .prism] {
            let widget = try MountedWidget(style: .fluid, theme: theme)
            widget.panel.orderFrontImperceptibly()
            let view = try #require(widget.views(of: WidgetMotionView.self).first)
            view.reduceMotion(false)
            await view.preparation?.value
            try? await Task.sleep(for: .milliseconds(650))
            await measureView(
                label: "chrome.idle.\(theme.rawValue).pulse",
                view: view, rootLayer: widget.panel.contentView?.layer)

            let compactErr = WidgetCard(
                kind: .error, message: "Groq needs an API key",
                detail: "Add a Groq API key in Settings to transcribe with Whisper.",
                copyText: "diag", isExpanded: false)
            await widget.show(compactErr, state: .idle)
            try? await Task.sleep(for: .milliseconds(300))
            await measureView(
                label: "chrome.errorCompact.\(theme.rawValue)",
                view: widget.views(of: WidgetMotionView.self).first,
                rootLayer: widget.panel.contentView?.layer)

            let expandedErr = WidgetCard(
                kind: .error, message: "Groq needs an API key",
                detail: "Add a Groq API key in Settings to transcribe with Whisper.",
                copyText: "diag", isExpanded: true)
            await widget.show(expandedErr, state: .idle)
            try? await Task.sleep(for: .milliseconds(300))
            await measureView(
                label: "chrome.errorExpanded.\(theme.rawValue)",
                view: widget.views(of: WidgetMotionView.self).first,
                rootLayer: widget.panel.contentView?.layer)

            LiveTranscriptCenter.shared.beginTake(id: UUID())
            LiveTranscriptCenter.shared.ingest(
                partialText: "Testing live transcript rendering on screen", state: .preview)
            await widget.show(WidgetCard(kind: .transcript, message: ""), state: .recording)
            try? await Task.sleep(for: .milliseconds(300))
            let txTask = Task {
                let words = ["with", "synthetic", "words", "arriving"]
                var acc = "Testing live transcript rendering on screen"
                for w in words {
                    try? await Task.sleep(for: .milliseconds(250))
                    if Task.isCancelled { return }
                    acc += " " + w
                    LiveTranscriptCenter.shared.ingest(partialText: acc, state: .preview)
                }
            }
            await measureView(
                label: "chrome.transcriptCard.\(theme.rawValue)",
                view: widget.views(of: WidgetMotionView.self).first,
                rootLayer: widget.panel.contentView?.layer)
            txTask.cancel()
            LiveTranscriptCenter.shared.endTakeNow()

            widget.settings.set(true, for: SettingsKeys.widgetDetailedView)
            widget.controller.clearAllTestOverrides()
            widget.appState.startRecording()
            await widget.settle()
            await measureView(
                label: "chrome.detailedViewRec.\(theme.rawValue)",
                view: widget.views(of: WidgetMotionView.self).first,
                rootLayer: widget.panel.contentView?.layer)
            await widget.appState.cancelDictation()
            widget.tearDown()

            let emberWidget = try MountedWidget(style: .ember, theme: theme)
            emberWidget.panel.orderFrontImperceptibly()
            LiveTranscriptCenter.shared.beginTake(id: UUID())
            LiveTranscriptCenter.shared.ingest(partialText: "Ember caption live dictation stream", state: .preview)
            await emberWidget.show(WidgetCard(kind: .transcript, message: ""), state: .recording)
            let caption = emberWidget.views(of: EmberCaptionView.self).first
            var capPhase = 0
            caption?.setSignal(
                color: WidgetTheme.named(theme).motionColors.color(for: .recording, style: .ember),
                level: {
                    capPhase += 1
                    return (capPhase % 8) < 3 ? -12 : -28
                })
            try? await Task.sleep(for: .milliseconds(300))
            let capTask = Task {
                let words = ["flowing", "across", "single", "line"]
                var acc = "Ember caption live dictation stream"
                for w in words {
                    try? await Task.sleep(for: .milliseconds(250))
                    if Task.isCancelled { return }
                    acc += " " + w
                    LiveTranscriptCenter.shared.ingest(partialText: acc, state: .preview)
                }
            }
            await measureView(
                label: "chrome.emberCaption.\(theme.rawValue)",
                view: nil,
                rootLayer: emberWidget.panel.contentView?.layer)
            capTask.cancel()
            LiveTranscriptCenter.shared.endTakeNow()
            emberWidget.tearDown()
        }
    }

    @Test(.enabled(if: enabled))
    func probe3PollersGrainAudioAndDetailedRec() async throws {
        print("=== PROBE 3: POLLERS, GRAIN, RECORDING AUDIO PATH, DETAILED REC ===")

        var fsWallMs: [Double] = []
        var fsInstr: [Double] = []
        var fsMach: [Double] = []
        for _ in 0..<40 {
            let s0 = PerfResourceSample.capture()
            _ = perfLegacyFullscreenDisplayIDs()
            let d = PerfResourceSample.capture().delta(since: s0)
            fsWallMs.append(d.wallSec * 1000)
            fsInstr.append(Double(d.instructions))
            fsMach.append(Double(d.machSyscalls))
        }
        print(
            String(
                format:
                    "poller name=FullScreenSpaces runs=40 medMs=%.3f p95Ms=%.3f minMs=%.3f maxMs=%.3f medInstr=%.0f medMach=%.1f",
                perfMedian(fsWallMs), perfPercentile(fsWallMs, 0.95), fsWallMs.min() ?? 0, fsWallMs.max() ?? 0,
                perfMedian(fsInstr), perfMedian(fsMach)
            )
        )

        var mtWallMs: [Double] = []
        var mtInstr: [Double] = []
        var mtMach: [Double] = []
        for _ in 0..<20 {
            let s0 = PerfResourceSample.capture()
            _ = MeetingAppDetector.runningCallApps()
            let d = PerfResourceSample.capture().delta(since: s0)
            mtWallMs.append(d.wallSec * 1000)
            mtInstr.append(Double(d.instructions))
            mtMach.append(Double(d.machSyscalls))
        }
        print(
            String(
                format:
                    "poller name=MeetingAppDetector runs=20 medMs=%.3f p95Ms=%.3f minMs=%.3f maxMs=%.3f medInstr=%.0f medMach=%.1f",
                perfMedian(mtWallMs), perfPercentile(mtWallMs, 0.95), mtWallMs.min() ?? 0, mtWallMs.max() ?? 0,
                perfMedian(mtInstr), perfMedian(mtMach)
            )
        )

        let g0 = PerfResourceSample.capture()
        _ = ThemeGrain.cgImage
        let g1 = PerfResourceSample.capture()
        _ = ThemeGrain.darkCGImage
        let g2 = PerfResourceSample.capture()
        _ = WidgetTheme.resolved(colors: .carbon, isDark: true).darkPaperGrainTile
        let g3 = PerfResourceSample.capture()
        print(
            String(
                format:
                    "grain lightMs=%.2f lightInstr=%.0f darkMs=%.2f darkInstr=%.0f widgetDarkColdMs=%.2f widgetDarkColdInstr=%.0f fpDeltaMB=%.2f",
                g1.delta(since: g0).wallSec * 1000, Double(g1.delta(since: g0).instructions),
                g2.delta(since: g1).wallSec * 1000, Double(g2.delta(since: g1).instructions),
                g3.delta(since: g2).wallSec * 1000, Double(g3.delta(since: g2).instructions),
                g3.delta(since: g0).footprintDeltaMB
            )
        )

        for (label, bufferSamples, pushesPerSec) in [("100ms-10Hz", 1600, 10), ("10ms-100Hz", 160, 100)] {
            let settings = SettingsScratch()
            settings.useStubTranscriptionProvider()
            settings.set(AppTheme.folio.rawValue, for: SettingsKeys.appTheme)
            settings.set(WidgetStyle.fluid.rawValue, for: SettingsKeys.widgetStyle)
            settings.set(true, for: SettingsKeys.widgetOverFullScreen)
            let fixture = IsolatedStore()
            let input = NullAudioInput()
            let state = AppState(
                makeDictationSession: { config in
                    let engine = try EngineSession(
                        modules: EngineModules(audio: input, stt: NullSTT()), policy: config.policy)
                    return EngineDictationSession(session: engine, input: input, events: await engine.events())
                },
                playSystemSound: { _ in },
                captureDeliveryOrigin: { nil },
                dictationRouter: DictationRouter(),
                store: fixture.store
            )
            state.startRecording()
            try? await Task.sleep(for: .milliseconds(100))
            let loud = Array(repeating: Float(0.25), count: bufferSamples)
            _ = await input.push(loud)
            try? await Task.sleep(for: .milliseconds(100))

            let intervalNs = UInt64(1_000_000_000 / pushesPerSec)
            let s0 = PerfResourceSample.capture()
            for _ in 0..<pushesPerSec {
                _ = await input.push(loud)
                try? await Task.sleep(for: .nanoseconds(intervalNs))
            }
            let d = PerfResourceSample.capture().delta(since: s0)
            print(
                String(
                    format:
                        "audio_path mode=%@ bufSamples=%d pushes=%d cpuPct=%.2f cpuMs=%.2f mInstr=%.2f pkgW/s=%.1f csw/s=%.1f levelDB=%.1f",
                    label, bufferSamples, pushesPerSec, d.cpuPct, d.cpuMs, Double(d.instructions) / 1e6,
                    d.pkgWakeupsPerSec, d.cswPerSec, state.currentMicrophoneLevelDB
                )
            )
            await state.cancelDictation()
            fixture.removeFiles()
            settings.restore()
        }

        let scroller = TranscriptScroller(
            style: TranscriptScroller.Style(
                axis: .vertical, font: .systemFont(ofSize: 14), lineHeight: 20,
                past: .secondaryLabelColor, fresh: .labelColor, correction: .systemYellow, fadeLength: 18))
        scroller.frame = NSRect(x: 0, y: 0, width: 268, height: 80)
        LiveTranscriptCenter.shared.beginTake(id: UUID())
        let ts0 = PerfResourceSample.capture()
        var text = ""
        for idx in 0..<30 {
            text += (idx == 0 ? "" : " ") + "word\(idx)"
            LiveTranscriptCenter.shared.ingest(partialText: text, state: .preview)
            scroller.refresh()
        }
        let tds = PerfResourceSample.capture().delta(since: ts0)
        LiveTranscriptCenter.shared.endTakeNow()
        print(
            String(
                format: "transcript_ingest words=30 wallMs=%.2f cpuMs=%.2f mInstr=%.2f",
                tds.wallSec * 1000, tds.cpuMs, Double(tds.instructions) / 1e6
            )
        )

        await perfEnsureAppLoop()
        for detailed in [false, true] {
            let widget = try MountedWidget(style: .fluid, theme: .folio)
            widget.panel.orderFrontImperceptibly()
            widget.settings.set(detailed, for: SettingsKeys.widgetDetailedView)
            widget.controller.clearAllTestOverrides()
            widget.appState.startRecording()
            await widget.settle()
            let spinCount = widget.views(of: NSProgressIndicator.self).count
            let frameBefore = widget.panel.frame
            let visible = widget.panel.occlusionState.contains(.visible)
            let view = widget.views(of: WidgetMotionView.self).first
            let s0 = PerfResourceSample.capture()
            try? await Task.sleep(for: .milliseconds(800))
            let d = PerfResourceSample.capture().delta(since: s0)
            let frameAfter = widget.panel.frame
            print(
                String(
                    format:
                        "detailed_iso detailed=%@ visible=%@ rate=%.0f pres=%@ moving=%@ spinners=%d layers=%d frame=%.0fx%.0f->%.0fx%.0f cpuPct=%.2f mInstr/s=%.2f csw/s=%.1f mach/s=%.1f",
                    String(detailed), String(visible), view?.frameRate ?? 0,
                    String(describing: widget.appState.presentationState),
                    String(widget.controller.isPanelMoving), spinCount,
                    perfCountLayers(in: widget.panel.contentView?.layer),
                    frameBefore.width, frameBefore.height, frameAfter.width, frameAfter.height,
                    d.cpuPct, d.mInstrPerSec, d.cswPerSec, d.machPerSec
                )
            )
            await widget.appState.cancelDictation()
            widget.tearDown()
        }
    }

    @Test(.enabled(if: enabled))
    func probe4BackgroundMemoryWindowLifecycle() async throws {
        await perfEnsureAppLoop()
        print("=== PROBE 4: BACKGROUND MEMORY & MAIN WINDOW LIFECYCLE ===")
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        settings.set(AppTheme.folio.rawValue, for: SettingsKeys.appTheme)
        settings.set(WidgetStyle.fluid.rawValue, for: SettingsKeys.widgetStyle)
        settings.set(true, for: SettingsKeys.widgetOverFullScreen)
        let fixture = IsolatedStore()
        defer {
            WindowManager.shared.close()
            fixture.removeFiles()
            settings.restore()
        }

        let state = AppState(
            makeDictationSession: { _ in
                let input = NullAudioInput()
                let engine = try EngineSession(modules: EngineModules(audio: input, stt: NullSTT()))
                return EngineDictationSession(session: engine, input: input, events: await engine.events())
            },
            playSystemSound: { _ in },
            captureDeliveryOrigin: { nil },
            dictationRouter: DictationRouter(),
            store: fixture.store
        )
        for idx in 0..<80 {
            fixture.store.addRecording(
                RecordingEntry(
                    id: UUID(), date: Date().addingTimeInterval(Double(-idx * 120)), duration: 14.5,
                    transcript: "Synthetic dictation entry number \(idx) with realistic text length for testing.",
                    provider: "local", model: "parakeet-tdt-0.6b-v3", fileName: "rec-\(idx).m4a"))
        }

        let sBare = PerfResourceSample.capture()
        print(
            String(
                format: "bg_mem phase=bare_before_widget fpMB=%.2f peakMB=%.2f",
                Double(sBare.physFootprint) / (1024 * 1024), Double(sBare.peakFootprint) / (1024 * 1024)
            )
        )

        let existing = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let widgetController = StatusWidgetController()
        widgetController.configure(appState: state)
        let panel = NSApplication.shared.windows.lazy.compactMap { $0 as? WidgetPanel }
            .first { !existing.contains(ObjectIdentifier($0)) }
        defer { panel?.close() }
        try? await Task.sleep(for: .milliseconds(800))

        let s0 = PerfResourceSample.capture()
        try? await Task.sleep(for: .milliseconds(1200))
        let dNever = PerfResourceSample.capture().delta(since: s0)
        print(
            String(
                format:
                    "bg_mem phase=never_opened_with_widget fpMB=%.2f peakMB=%.2f cpuPct=%.2f pkgW/s=%.1f intW/s=%.1f csw/s=%.1f",
                dNever.footprintMB, dNever.peakMB, dNever.cpuPct, dNever.pkgWakeupsPerSec, dNever.intWakeupsPerSec,
                dNever.cswPerSec
            )
        )

        WindowManager.shared.configure(appState: state)
        for pane in [Pane.recordings, .general, .appearance, .meetings] {
            WindowManager.shared.show(pane: pane)
            try? await Task.sleep(for: .milliseconds(450))
            let sp = PerfResourceSample.capture()
            print(
                String(
                    format: "bg_mem phase=open_%@ fpMB=%.2f peakMB=%.2f",
                    pane.rawValue, Double(sp.physFootprint) / (1024 * 1024),
                    Double(sp.peakFootprint) / (1024 * 1024)
                )
            )
        }

        WindowManager.shared.show(pane: .general)
        try? await Task.sleep(for: .milliseconds(300))
        let sOpen = PerfResourceSample.capture()
        try? await Task.sleep(for: .milliseconds(1200))
        let dOpen = PerfResourceSample.capture().delta(since: sOpen)
        print(
            String(
                format:
                    "bg_mem phase=open_general_steady fpMB=%.2f peakMB=%.2f cpuPct=%.2f pkgW/s=%.1f intW/s=%.1f csw/s=%.1f",
                dOpen.footprintMB, dOpen.peakMB, dOpen.cpuPct, dOpen.pkgWakeupsPerSec, dOpen.intWakeupsPerSec,
                dOpen.cswPerSec
            )
        )

        WindowManager.shared.close()
        try? await Task.sleep(for: .milliseconds(800))
        let sClosed = PerfResourceSample.capture()
        try? await Task.sleep(for: .milliseconds(1200))
        let dClosed = PerfResourceSample.capture().delta(since: sClosed)
        print(
            String(
                format:
                    "bg_mem phase=after_close fpMB=%.2f peakMB=%.2f cpuPct=%.2f pkgW/s=%.1f intW/s=%.1f csw/s=%.1f",
                dClosed.footprintMB, dClosed.peakMB, dClosed.cpuPct, dClosed.pkgWakeupsPerSec, dClosed.intWakeupsPerSec,
                dClosed.cswPerSec
            )
        )
    }

    @Test(.enabled(if: enabled))
    func probe5LaunchCriticalPath() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        print("=== PROBE 5: LAUNCH CRITICAL PATH (COLD PROCESS) ===")
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        settings.set(AppTheme.folio.rawValue, for: SettingsKeys.appTheme)
        settings.set(WidgetStyle.fluid.rawValue, for: SettingsKeys.widgetStyle)
        settings.set(false, for: SettingsKeys.widgetOverFullScreen)
        defer { settings.restore() }

        func timeStep<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
            let s0 = PerfResourceSample.capture()
            let result = try work()
            let d = PerfResourceSample.capture().delta(since: s0)
            print(
                String(
                    format: "launch step=%@ wallMs=%.2f cpuMs=%.2f mInstr=%.2f fpDeltaMB=%.2f fpMB=%.2f",
                    name, d.wallSec * 1000, d.cpuMs, Double(d.instructions) / 1e6,
                    d.footprintDeltaMB, d.footprintMB
                )
            )
            return result
        }

        let launchTotal0 = PerfResourceSample.capture()
        timeStep("ThemeAppearance.apply") { ThemeAppearance.apply(.light) }
        let assembly = try timeStep("VoiceAssembly.rustForLaunch") { try VoiceAssembly.rustForLaunch() }
        timeStep("BackgroundCursor.enable") { BackgroundCursor.enable() }
        timeStep("LoginItem.state") { _ = LoginItem.state() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = timeStep("makeAppState") {
            assembly.makeAppState(dictationRouter: DictationRouter(), store: fixture.store)
        }
        let meetingRoot = TestDataRoot.url.appending(path: "launch-meetings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: meetingRoot) }
        let meetingStore = timeStep("MeetingStore.init") { MeetingStore(rootURL: meetingRoot) }
        let speakerStore = timeStep("MeetingSpeakerStore.init") {
            MeetingSpeakerStore(fileURL: meetingRoot.appending(path: "speakers.json"))
        }
        _ = timeStep("makeMeetingCoordinator") {
            assembly.makeMeetingCoordinator(for: appState, store: meetingStore, speakerStore: speakerStore)
        }
        _ = timeStep("BrandAssets.menuBarIcon") { BrandAssets.menuBarIcon }
        let statusItem = timeStep("StatusItemController.init") { StatusItemController() }
        _ = statusItem
        let beforeMenuReady = PerfResourceSample.capture().delta(since: launchTotal0)
        print(
            String(
                format: "launch_subtotal_before_widget wallMs=%.2f cpuMs=%.2f mInstr=%.2f fpMB=%.2f",
                beforeMenuReady.wallSec * 1000, beforeMenuReady.cpuMs, Double(beforeMenuReady.instructions) / 1e6,
                beforeMenuReady.footprintMB
            )
        )

        let existing = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let controller = StatusWidgetController()
        timeStep("StatusWidgetController.configure") { controller.configure(appState: appState) }
        let panel = NSApplication.shared.windows.lazy.compactMap { $0 as? WidgetPanel }
            .first { !existing.contains(ObjectIdentifier($0)) }
        panel?.close()

        let mcpStart = PerfResourceSample.capture()
        let listener = MCPHTTPListener()
        try await listener.start(port: 0) { _ in .error(statusCode: 404, .invalidRequest("test")) }
        let mcpDelta = PerfResourceSample.capture().delta(since: mcpStart)
        print(
            String(
                format: "launch step=MCPHTTPListener.start wallMs=%.2f cpuMs=%.2f mInstr=%.2f fpDeltaMB=%.2f fpMB=%.2f",
                mcpDelta.wallSec * 1000, mcpDelta.cpuMs, Double(mcpDelta.instructions) / 1e6,
                mcpDelta.footprintDeltaMB, mcpDelta.footprintMB
            )
        )
        await listener.stop()
    }
}
