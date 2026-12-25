import CoreGraphics
import Foundation
import Metal
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget shader early-out pixel parity")
struct WidgetShaderParityTests {
    private static func makeMotion(for style: WidgetStyle) -> any WidgetMotion {
        switch style {
        case .fluid: FluidMotion()
        case .matrix: MatrixMotion()
        case .voiceBars: VoiceBarsMotion()
        case .voiceWave: VoiceWaveMotion()
        case .ember: EmberMotion()
        }
    }

    private static func baselineSource(for finish: WidgetFinish) -> String {
        let current = WidgetShader.source(for: finish)
        switch finish {
        case .glow:
            return
                current
                .replacingOccurrences(of: "    if (radial >= 20.5) return float4(0.0);\n", with: "")
                .replacingOccurrences(of: "    if (centerD >= 2.0 * aa) return float4(0.0);\n", with: "")
        case .ink:
            var source = current
            for cutoff in ["4.2", "5.5", "6.0", "7.0"] {
                source = source.replacingOccurrences(
                    of: "    if (d > \(cutoff)) return float4(0.0);\n", with: "")
            }
            return source
        }
    }

    private static func maxChannelDiff(
        current: WidgetRenderer,
        baseline: WidgetRenderer,
        motion: any WidgetMotion,
        pace: WidgetMotionPace,
        theme: WidgetTheme,
        texA: any MTLTexture,
        texB: any MTLTexture,
        bytesA: inout [UInt8],
        bytesB: inout [UInt8]
    ) throws -> Int {
        let cmdA = try #require(
            current.encode(
                motion, inkTone: pace.inkTone, inkShadow: theme.inkShadow,
                isDarkPaper: theme.isDark, into: WidgetRenderer.pass(into: texA)))
        let cmdB = try #require(
            baseline.encode(
                motion, inkTone: pace.inkTone, inkShadow: theme.inkShadow,
                isDarkPaper: theme.isDark, into: WidgetRenderer.pass(into: texB)))
        cmdA.commit()
        cmdB.commit()
        cmdA.waitUntilCompleted()
        cmdB.waitUntilCompleted()
        let region = MTLRegionMake2D(0, 0, texA.width, texA.height)
        let rowBytes = texA.width * 4
        texA.getBytes(&bytesA, bytesPerRow: rowBytes, from: region, mipmapLevel: 0)
        texB.getBytes(&bytesB, bytesPerRow: rowBytes, from: region, mipmapLevel: 0)
        var maxDiff = 0
        for idx in 0..<bytesA.count {
            let diff = abs(Int(bytesA[idx]) - Int(bytesB[idx]))
            if diff > maxDiff { maxDiff = diff }
        }
        return maxDiff
    }

    @Test(
        "shader early-outs stay within 1 of 255 across all styles, colors, modes, scales, and cancel after loud voice")
    func shaderEarlyOutsMatchBaselineWithinOneLSB() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let dt = 1.0 / 60.0

        for finish in [WidgetFinish.ink, .glow] {
            let currentSource = WidgetShader.source(for: finish)
            let baseSource = Self.baselineSource(for: finish)
            #expect(baseSource != currentSource, "baseline source did not strip early-out for \(finish)")
            let currentLib = try device.makeLibrary(source: currentSource, options: nil)
            let baselineLib = try device.makeLibrary(source: baseSource, options: nil)
            let colorSets = ThemeColors.allCases.filter {
                WidgetTheme.resolved(colors: $0, isDark: false).finish == finish
            }

            for style in WidgetStyle.allCases {
                let sampleMotion = Self.makeMotion(for: style)
                let currentRenderer = try WidgetRenderer.make(
                    shader: sampleMotion.shader, finish: finish, device: device, queue: queue, library: currentLib)
                let baselineRenderer = try WidgetRenderer.make(
                    shader: sampleMotion.shader, finish: finish, device: device, queue: queue, library: baselineLib)
                let scales = (style == .ember || style == .fluid) ? [1, 2, 3, 6] : [2]

                for scale in scales {
                    let texW = Int((sampleMotion.canvas.width * sampleMotion.fit * CGFloat(scale)).rounded())
                    let texH = Int((sampleMotion.canvas.height * sampleMotion.fit * CGFloat(scale)).rounded())
                    let desc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: WidgetRenderer.pixelFormat, width: texW, height: texH, mipmapped: false)
                    desc.usage = .renderTarget
                    desc.storageMode = .shared
                    let texA = try #require(device.makeTexture(descriptor: desc))
                    let texB = try #require(device.makeTexture(descriptor: desc))
                    var bytesA = [UInt8](repeating: 0, count: texW * texH * 4)
                    var bytesB = [UInt8](repeating: 0, count: texW * texH * 4)

                    for colors in colorSets {
                        for isDark in [false, true] {
                            let theme = WidgetTheme.resolved(colors: colors, isDark: isDark)
                            let motion = Self.makeMotion(for: style)
                            var pace = WidgetMotionPace(style: style, theme: theme)
                            var clock = 0.0

                            var speechTick = 0
                            let scenarios: [(String, WidgetAnimationInput, Int, Int)] = [
                                ("idle", WidgetAnimationInput(state: .idle), 12, 12),
                                ("listening", WidgetAnimationInput(state: .listening), 8, 8),
                                ("starting", WidgetAnimationInput(state: .starting), 6, 6),
                                ("startingSlowly", WidgetAnimationInput(state: .startingSlowly), 6, 6),
                                ("recQuiet", WidgetAnimationInput(state: .recording, levelProvider: { -46 }), 8, 8),
                                (
                                    "recLoud",
                                    WidgetAnimationInput(
                                        state: .recording,
                                        levelProvider: {
                                            speechTick += 1
                                            return speechTick.isMultiple(of: 5) ? -30 : -4
                                        }), 45, 15
                                ),
                                ("cancelAfterLoud", WidgetAnimationInput(state: .cancelled), 30, 2),
                                ("processing", WidgetAnimationInput(state: .processing), 12, 12),
                                ("processingStalled", WidgetAnimationInput(state: .processingStalled), 8, 8),
                                ("speaking", WidgetAnimationInput(state: .speaking), 12, 12),
                                ("paused", WidgetAnimationInput(state: .paused), 6, 6),
                            ]

                            for (name, input, steps, sampleEvery) in scenarios {
                                pace.enter(input.state, at: clock)
                                for step in 1...steps {
                                    clock += dt
                                    motion.advance(pace.frame(input, after: dt, at: clock, reduced: false))
                                    guard step.isMultiple(of: sampleEvery) || step == steps else { continue }
                                    let diff = try Self.maxChannelDiff(
                                        current: currentRenderer, baseline: baselineRenderer,
                                        motion: motion, pace: pace, theme: theme,
                                        texA: texA, texB: texB, bytesA: &bytesA, bytesB: &bytesB)
                                    #expect(
                                        diff <= 1,
                                        "diff=\(diff) finish=\(finish) style=\(style.rawValue) colors=\(colors.rawValue) dark=\(isDark) scale=\(scale) state=\(name) step=\(step)"
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
