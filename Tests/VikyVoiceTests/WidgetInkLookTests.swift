import AppKit
import Metal
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget ink look", .serialized, IsolatedSettings())
struct WidgetInkLookTests {
    @Test("ink tones crossfade together with the same easing and faster cancel as glow tint")
    func inkTonesCrossfadeTogether() {
        var pace = WidgetMotionPace(style: .fluid, finish: .ink)
        let idle = WidgetTheme.folioInkPalette.idle
        let recording = WidgetTheme.folioInkPalette.recording
        let cancelled = WidgetTheme.folioInkPalette.cancellation
        _ = pace.frame(WidgetAnimationInput(state: .idle), after: 0, at: 10, reduced: false)
        #expect(pace.inkTone == idle)
        #expect(!pace.isTintMoving)

        pace.enter(.recording, at: 10)
        _ = pace.frame(WidgetAnimationInput(state: .recording), after: 0.17, at: 10.17, reduced: false)
        #expect(pace.isTintMoving)
        let half = idle.mixed(toward: recording, fraction: 0.5)
        #expect(pace.inkTone.deep.distance(to: half.deep) < 0.02)
        #expect(pace.inkTone.body.distance(to: half.body) < 0.02)
        #expect(pace.inkTone.pale.distance(to: half.pale) < 0.02)
        #expect(pace.tint.distance(to: half.body) < 0.02)

        _ = pace.frame(WidgetAnimationInput(state: .recording), after: 0.17, at: 10.34, reduced: false)
        #expect(pace.inkTone == recording)
        #expect(!pace.isTintMoving)

        pace.enter(.cancelled, at: 20)
        var clock = 20.0
        for _ in 0..<5 {
            clock += WidgetMotionPace.firstStep
            _ = pace.frame(
                WidgetAnimationInput(state: .cancelled), after: WidgetMotionPace.firstStep, at: clock, reduced: false)
        }
        let p = (5 * WidgetMotionPace.firstStep) / 0.18
        let eased = p * p * (3 - 2 * p)
        let cancelMid = recording.mixed(toward: cancelled, fraction: eased)
        #expect(pace.isTintMoving)
        #expect(pace.inkTone.deep.distance(to: cancelMid.deep) < 0.02)
        #expect(pace.inkTone.body.distance(to: cancelMid.body) < 0.02)
        #expect(pace.inkTone.pale.distance(to: cancelMid.pale) < 0.02)

        for _ in 0..<6 {
            clock += WidgetMotionPace.firstStep
            _ = pace.frame(
                WidgetAnimationInput(state: .cancelled), after: WidgetMotionPace.firstStep, at: clock, reduced: false)
        }
        #expect(pace.inkTone == cancelled)
        #expect(!pace.isTintMoving)

        var emberPace = WidgetMotionPace(style: .ember, finish: .ink)
        let rose = WidgetTheme.folioInkPalette.emberCapture
        let processing = WidgetTheme.folioInkPalette.processing
        emberPace.setTint(rose.body)
        #expect(emberPace.inkTone == rose)
        _ = emberPace.frame(WidgetAnimationInput(state: .processing), after: 0.17, at: 30.17, reduced: false)
        let handoffMid = rose.mixed(toward: processing, fraction: 0.5)
        #expect(emberPace.inkTone.deep.distance(to: handoffMid.deep) < 0.02)
        #expect(emberPace.inkTone.body.distance(to: handoffMid.body) < 0.02)
        #expect(emberPace.inkTone.pale.distance(to: handoffMid.pale) < 0.02)
    }

    @Test("cold-start silhouette paints the state body tone for every style", arguments: WidgetStyle.allCases)
    func coldStartSilhouetteUsesBodyTone(style: WidgetStyle) async {
        let panel = ScreenedPanel(size: style.widgetSize)
        defer { panel.close() }
        let view = style.makeView(renderers: WidgetRendererCache(makeDevice: { nil }), finish: .ink)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        for state in [WidgetVisualState.idle, .startingSlowly, .recording, .processing, .speaking, .paused, .cancelled]
        {
            view.update(WidgetAnimationInput(state: state, levelProvider: state.isVoiceReactive ? { -16 } : nil))
            let expected = WidgetTheme.folioInkPalette.tone(for: state, style: style).body
            #expect(await view.comesTo { view.shownColor == expected })
        }
    }

    @Test(
        "ink animations stay inside the 40 pt capsule at loudest level and during cancel shake",
        arguments: WidgetStyle.allCases)
    func inkStaysInsideCapsuleAtLoudestAndCancel(style: WidgetStyle) async throws {
        let stage = try await WidgetStage(style: style, finish: .ink, scale: 2)
        let loud = try stage.play(
            WidgetAnimationInput(state: .recording, levelProvider: { -6 }), frames: 60, drawsAll: false)
        let cancel = try stage.play(WidgetAnimationInput(state: .cancelled), frames: 12, drawsAll: true)
        let frames = loud + cancel
        let widgetSize = style.widgetSize
        let halfW = Double(widgetSize.width) / 2
        let halfH = Double(widgetSize.height) / 2
        let cornerRadius = min(halfW, halfH)
        let straightHalf = max(0, halfW - cornerRadius)
        let fit = Double(stage.canvasFit)
        let canvasW = Double(stage.canvasSize.width)
        let canvasH = Double(stage.canvasSize.height)

        for frame in frames {
            let width = frame.width
            let height = frame.pixels.count / max(1, width)
            var escaped = 0
            for y in 0..<height {
                for x in 0..<width {
                    let alpha = frame.pixels[y * width + x].w
                    guard alpha > 25 else { continue }
                    let px = ((Double(x) + 0.5) / Double(width) - 0.5) * canvasW * fit
                    let py = ((Double(y) + 0.5) / Double(height) - 0.5) * canvasH * fit
                    let dx = max(0, abs(px) - straightHalf)
                    let dy = abs(py)
                    let outside = (dx * dx + dy * dy).squareRoot() - cornerRadius
                    if outside > 0.35 { escaped += 1 }
                }
            }
            #expect(escaped == 0, "\(style) painted \(escaped) pixels outside the 40 pt capsule")
        }
    }

    @Test("ink stays crisp at both 1x and 2x scale", arguments: WidgetStyle.allCases)
    func inkStaysCrispAtOneXAndTwoX(style: WidgetStyle) async throws {
        for scale in [1, 2] {
            let stage = try await WidgetStage(style: style, finish: .ink, scale: scale)
            let picture = try #require(
                stage.play(
                    WidgetAnimationInput(state: .recording, levelProvider: { -14 }), frames: 30, drawsAll: false
                ).last)
            let peakAlpha = picture.pixels.map(\.w).max() ?? 0
            let solidCount = picture.pixels.count { $0.w >= 180 }
            #expect(peakAlpha >= 210, "\(style) at \(scale)x lacked crisp opaque ink: peakAlpha=\(peakAlpha)")
            #expect(solidCount > 8, "\(style) at \(scale)x had too few opaque pixels: \(solidCount)")
        }
    }

    @Test("Folio Ember ring stays hollow and caption rim uses rose without orange")
    func emberInkStaysHollowAndCaptionRimUsesStateColor() async throws {
        let stage = try await WidgetStage(style: .ember, finish: .ink, scale: 2)
        let recording = try #require(
            stage.play(
                WidgetAnimationInput(state: .recording, levelProvider: { -10 }), frames: 45, drawsAll: false
            ).last)
        let cancel = try #require(
            stage.play(WidgetAnimationInput(state: .cancelled), frames: 6, drawsAll: false).last)
        for frame in [recording, cancel] {
            let width = frame.width
            let height = frame.pixels.count / max(1, width)
            let centerX = Double(width) / 2
            let centerY = Double(height) / 2
            var maxCenterAlpha: UInt8 = 0
            for y in 0..<height {
                for x in 0..<width {
                    let dx = (Double(x) + 0.5 - centerX) / 2
                    let dy = (Double(y) + 0.5 - centerY) / 2
                    if dx * dx + dy * dy <= 25 {
                        maxCenterAlpha = max(maxCenterAlpha, frame.pixels[y * width + x].w)
                    }
                }
            }
            #expect(maxCenterAlpha <= 2, "Folio Ember center leaked alpha \(maxCenterAlpha)")
        }

        let caption = EmberCaptionView(theme: .folio)
        let rose = WidgetTheme.folio.motionColors.color(for: .recording, style: .ember)
        caption.setSignal(color: rose, level: { -18 }, resetTint: true)
        let shownRecording = try #require(caption.displayedTint)
        #expect(shownRecording.distance(to: rose) < 0.02)
        #expect(shownRecording.blue > shownRecording.green)

        let processing = WidgetTheme.folio.motionColors.color(for: .processing, style: .ember)
        caption.setSignal(color: processing, level: nil, resetTint: true)
        let shownProcessing = try #require(caption.displayedTint)
        #expect(shownProcessing.distance(to: processing) < 0.02)
    }

    @Test("ribbon companion pipeline is compiled only for ink wave and never for glow")
    func prismNeverCompilesRibbonCompanionPipeline() async throws {
        let cache = WidgetRendererCache(makeDevice: MTLCreateSystemDefaultDevice)
        for shader in [WidgetShader.fluid, .ember, .matrix, .bars, .wave] {
            let glow = try await cache.renderer(for: shader, finish: .glow)
            #expect(glow.companionPipeline == nil)
            let ink = try await cache.renderer(for: shader, finish: .ink)
            if shader == .wave {
                #expect(ink.companionPipeline != nil)
            } else {
                #expect(ink.companionPipeline == nil)
            }
        }
    }

    @Test("voice shape contrasts clearly against its capsule across all eight sets and both modes")
    func voiceShapeStandsOutAgainstCapsuleAcrossAllSetsAndModes() async throws {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
            0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        func peakContrast(of glimpse: WidgetGlimpse, against bg: Color.Resolved) -> Double {
            let bgR = Double(bg.red)
            let bgG = Double(bg.green)
            let bgB = Double(bg.blue)
            let bgLum = luminance(bgR, bgG, bgB)
            var peak = 1.0
            for px in glimpse.pixels {
                let a = Double(px.w) / 255
                guard a > 0.35 else { continue }
                let r = Double(px.z) / 255 + bgR * (1 - a)
                let g = Double(px.y) / 255 + bgG * (1 - a)
                let b = Double(px.x) / 255 + bgB * (1 - a)
                let lum = luminance(r, g, b)
                peak = max(peak, (max(lum, bgLum) + 0.05) / (min(lum, bgLum) + 0.05))
            }
            return peak
        }

        for colors in ThemeColors.allCases {
            for isDark in [false, true] {
                let theme = WidgetTheme.resolved(colors: colors, isDark: isDark)
                let bg: Color.Resolved =
                    if theme.usesVibrancy {
                        Color.Resolved(
                            colorSpace: .sRGB,
                            red: theme.chrome.glassTint.red * theme.chrome.glassTint.opacity
                                + (isDark ? 0.12 : 0.93) * (1 - theme.chrome.glassTint.opacity),
                            green: theme.chrome.glassTint.green * theme.chrome.glassTint.opacity
                                + (isDark ? 0.12 : 0.94) * (1 - theme.chrome.glassTint.opacity),
                            blue: theme.chrome.glassTint.blue * theme.chrome.glassTint.opacity
                                + (isDark ? 0.15 : 0.96) * (1 - theme.chrome.glassTint.opacity),
                            opacity: 1)
                    } else {
                        theme.chrome.paperFill
                    }
                for style in WidgetStyle.allCases {
                    let capsuleBg = theme.usesVibrancy && style == .ember ? theme.chrome.emberSurface : bg
                    let stage = try await WidgetStage(style: style, theme: theme, scale: 2)
                    let frame = try #require(
                        stage.play(
                            WidgetAnimationInput(state: .recording, levelProvider: { -14 }),
                            frames: 36, drawsAll: false
                        ).last)
                    let ratio = peakContrast(of: frame, against: capsuleBg)
                    let floor = colors == .dusk && !isDark ? 1.5 : 2.1
                    #expect(
                        ratio >= floor,
                        "\(colors.rawValue).\(isDark ? "dark" : "light") \(style) voice contrast \(ratio) < \(floor)")
                }
            }
        }
    }
}
