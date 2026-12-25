import AppKit
import SwiftUI

enum WidgetFinish: String, CaseIterable, Equatable, Hashable, Sendable {
    case glow
    case ink
}

enum WidgetCapsuleRim: Equatable, Hashable, Sendable {
    case resting
    case listening
    case alert

    static func resolve(state: WidgetVisualState, card: WidgetCard?) -> Self {
        if let card {
            switch card.kind {
            case .error, .status(.cancelled), .status(.microphoneUnavailable): return .alert
            default: break
            }
        }
        return switch state {
        case .listening: .listening
        case .cancelled: .alert
        default: .resting
        }
    }
}

struct InkTone: Equatable, Sendable {
    var deep: StateColor
    var body: StateColor
    var pale: StateColor

    func mixed(toward other: InkTone, fraction: Double) -> InkTone {
        InkTone(
            deep: deep.mixed(toward: other.deep, fraction: fraction),
            body: body.mixed(toward: other.body, fraction: fraction),
            pale: pale.mixed(toward: other.pale, fraction: fraction))
    }

    static func hex(_ deep: UInt32, _ body: UInt32, _ pale: UInt32) -> InkTone {
        InkTone(deep: .hex(deep), body: .hex(body), pale: .hex(pale))
    }
}

extension StateColor {
    static func hex(_ value: UInt32) -> StateColor {
        StateColor(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}

struct WidgetTheme: Equatable, Hashable, Sendable {
    struct InkPalette: Equatable, Sendable {
        let idle: InkTone
        let startingSlowly: InkTone
        let recording: InkTone
        let emberCapture: InkTone
        let processing: InkTone
        let speaking: InkTone
        let paused: InkTone
        let cancellation: InkTone

        func tone(for state: WidgetVisualState, style: WidgetStyle) -> InkTone {
            style == .ember && (state == .recording || state == .listening) ? emberCapture : tone(for: state)
        }

        func tone(for state: WidgetVisualState) -> InkTone {
            switch state {
            case .idle, .starting: idle
            case .startingSlowly: startingSlowly
            case .listening, .recording: recording
            case .processing, .processingStalled: processing
            case .speaking: speaking
            case .paused: paused
            case .cancelled: cancellation
            }
        }

        func tone(matchingBody color: StateColor) -> InkTone {
            let candidates = [
                idle, startingSlowly, recording, emberCapture, processing, speaking, paused, cancellation,
            ]
            func distance(_ tone: InkTone) -> Double {
                abs(tone.body.red - color.red) + abs(tone.body.green - color.green) + abs(tone.body.blue - color.blue)
            }
            if let match = candidates.min(by: { distance($0) < distance($1) }), distance(match) < 0.05 {
                return match
            }
            return InkTone(
                deep: color.mixed(toward: StateColor(red: 0.14, green: 0.08, blue: 0.16), fraction: 0.48),
                body: color,
                pale: color.mixed(toward: StateColor(red: 0.97, green: 0.94, blue: 0.96), fraction: 0.58))
        }
    }

    struct MotionColors: Equatable, Sendable {
        let idle: StateColor
        let starting: StateColor
        let startingSlowly: StateColor
        let recording: StateColor
        let emberCapture: StateColor
        let processing: StateColor
        let speaking: StateColor
        let paused: StateColor
        let cancellation: StateColor

        init(
            idle: StateColor,
            starting: StateColor,
            startingSlowly: StateColor,
            recording: StateColor,
            emberCapture: StateColor,
            processing: StateColor,
            speaking: StateColor,
            paused: StateColor,
            cancellation: StateColor
        ) {
            self.idle = idle
            self.starting = starting
            self.startingSlowly = startingSlowly
            self.recording = recording
            self.emberCapture = emberCapture
            self.processing = processing
            self.speaking = speaking
            self.paused = paused
            self.cancellation = cancellation
        }

        init(from palette: InkPalette) {
            idle = palette.idle.body
            starting = palette.idle.body
            startingSlowly = palette.startingSlowly.body
            recording = palette.recording.body
            emberCapture = palette.emberCapture.body
            processing = palette.processing.body
            speaking = palette.speaking.body
            paused = palette.paused.body
            cancellation = palette.cancellation.body
        }

        func color(for state: WidgetVisualState, style: WidgetStyle) -> StateColor {
            style == .ember && (state == .recording || state == .listening) ? emberCapture : color(for: state)
        }

        func color(for state: WidgetVisualState) -> StateColor {
            switch state {
            case .idle: idle
            case .starting: starting
            case .startingSlowly: startingSlowly
            case .listening, .recording: recording
            case .processing, .processingStalled: processing
            case .speaking: speaking
            case .paused: paused
            case .cancelled: cancellation
            }
        }
    }

    struct ChromeTokens: Equatable, Hashable, Sendable {
        let title: Color.Resolved
        let label: Color.Resolved
        let accent: Color.Resolved
        let voice: Color.Resolved
        let alert: Color.Resolved
        let errorIcon: Color.Resolved
        let success: Color.Resolved
        let divider: Color.Resolved
        let border: Color.Resolved
        let paperFill: Color.Resolved
        let capsuleBorder: Color.Resolved
        let listeningBorder: Color.Resolved
        let alertBorder: Color.Resolved
        let topHighlight: Color.Resolved
        let bottomEdge: Color.Resolved
        let glassTint: Color.Resolved
        let emberSurface: Color.Resolved
        let primaryFill: Color.Resolved
        let primaryHoverFill: Color.Resolved
        let onPrimary: Color.Resolved
        let destructiveFill: Color.Resolved
        let destructiveHoverFill: Color.Resolved
        let onDestructive: Color.Resolved
        let stopFill: Color.Resolved
        let stopHoverFill: Color.Resolved
        let onStop: Color.Resolved
        let ghostFill: Color.Resolved
        let ghostHoverFill: Color.Resolved
        let ghostForeground: Color.Resolved
        let roundControlFill: Color.Resolved
        let roundControlHoverFill: Color.Resolved
        let roundControlForeground: Color.Resolved
        let roundControlBorder: Color.Resolved
        let dismissForeground: Color.Resolved
        let dismissHoverForeground: Color.Resolved
        let dismissHoverFill: Color.Resolved
        let meterTrack: Color.Resolved
        let downloadPercent: Color.Resolved
        let pausedLabel: Color.Resolved
        let cancelledLabel: Color.Resolved
        let noSpeechLabel: Color.Resolved
        let transcriptPast: Color.Resolved
        let transcriptFresh: Color.Resolved
        let transcriptCorrection: Color.Resolved
        let captionPast: Color.Resolved
        let captionFresh: Color.Resolved
        let captionCorrection: Color.Resolved
        let captionLabel: Color.Resolved
        let captionTitle: Color.Resolved
        let captionShadow: Color.Resolved
        let captionShadowOpacity: Float
        let captionRim: Color.Resolved
        let routeTagBackground: Color.Resolved
        let routeTagForeground: Color.Resolved
        let badgeSuccessFill: Color.Resolved
        let badgeFailureFill: Color.Resolved
        let badgeForeground: Color.Resolved
        let badgeSuccessRim: Color.Resolved
        let badgeFailureRim: Color.Resolved
        let badgeShadow: Color.Resolved
        let fiberLight: Color.Resolved
        let fiberShadow: Color.Resolved
    }

    let colors: ThemeColors
    let isDark: Bool
    let motionColors: MotionColors
    let inkPalette: InkPalette
    let inkShadow: StateColor
    let chrome: ChromeTokens

    var id: AppTheme { colors.theme }
    var finish: WidgetFinish { id.widgetFinish }
    var usesVibrancy: Bool { id == .prism }
    var colorScheme: ColorScheme { isDark ? .dark : .light }
    var buttonCornerRadius: CGFloat { id == .folio ? 10 : 8 }
    var buttonBold: Bool { id == .folio }
    var buttonBorderWidth: CGFloat { id == .folio ? 0.8 : 0.6 }
    var brightensOnHover: Bool { id == .prism }

    var darkVariant: WidgetTheme {
        isDark ? self : WidgetTheme.resolved(colors: colors, isDark: true)
    }

    static func == (lhs: WidgetTheme, rhs: WidgetTheme) -> Bool {
        lhs.colors == rhs.colors && lhs.isDark == rhs.isDark
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(colors)
        hasher.combine(isDark)
    }

    @MainActor
    static func isDark(mode: AppearanceMode, appearance: NSAppearance?) -> Bool {
        switch mode {
        case .light: false
        case .dark: true
        case .system:
            (appearance ?? NSApp?.effectiveAppearance)?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
    }

    @MainActor
    static func resolved(colors: ThemeColors, mode: AppearanceMode, appearance: NSAppearance?) -> WidgetTheme {
        resolved(colors: colors, isDark: isDark(mode: mode, appearance: appearance))
    }

    static func resolved(colors: ThemeColors, colorScheme: ColorScheme) -> WidgetTheme {
        resolved(colors: colors, isDark: colorScheme == .dark)
    }

    static func named(_ id: AppTheme) -> WidgetTheme {
        switch id {
        case .folio: .folio
        case .prism: .prism
        }
    }

    static func forFinish(_ finish: WidgetFinish) -> WidgetTheme {
        switch finish {
        case .glow: .prism
        case .ink: .folio
        }
    }

    static let folio = WidgetTheme.resolved(colors: .lilac, isDark: false)
    static let prism = WidgetTheme.resolved(colors: .dusk, isDark: true)
    static let folioInkPalette = folio.inkPalette

    func rimStroke(for rim: WidgetCapsuleRim) -> (color: Color.Resolved, width: CGFloat) {
        switch rim {
        case .resting: (chrome.capsuleBorder, 1)
        case .listening: (chrome.listeningBorder, 1.5)
        case .alert: (chrome.alertBorder, 1.1)
        }
    }

    static func nsColor(_ resolved: Color.Resolved) -> NSColor {
        NSColor(
            srgbRed: CGFloat(resolved.red),
            green: CGFloat(resolved.green),
            blue: CGFloat(resolved.blue),
            alpha: CGFloat(resolved.opacity)
        )
    }

    static func color(_ resolved: Color.Resolved) -> Color {
        Color(resolved)
    }

    static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    private static func dynamicColor(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    private static func whiteNS(_ alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
    }

    private static func blackNS(_ alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: alpha)
    }

    static let prismGlassTint = dynamicColor(whiteNS(0.55), blackNS(0.48))
    static let prismTitle = dynamicColor(rgb(0x1A1A_1F), rgb(0xF2F2_F5))
    static let prismLabel = dynamicColor(rgb(0x6A6A_72), rgb(0xA6A6_B0))
    static let prismBorder = dynamicColor(blackNS(0.08), whiteNS(0.12))
    static let prismStop = Color(nsColor: rgb(0xC7413D))
    static let prismRed = Color(red: 235.0 / 255, green: 90.0 / 255, blue: 82.0 / 255)
    static let prismAlert = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(prismRed) : rgb(0xB3302C)
        })

    static let folioGrainPatternColor: CGColor? = {
        guard let cgImage = ThemeGrain.cgImage else { return nil }
        let size = NSSize(width: ThemeGrain.tilePoints, height: ThemeGrain.tilePoints)
        return NSColor(patternImage: NSImage(cgImage: cgImage, size: size)).cgColor
    }()

    @MainActor
    private static var darkGrainCache: [ThemeColors: (cgImage: CGImage, tileImage: Image, patternColor: CGColor)] = [:]

    @MainActor
    var darkPaperGrainTile: Image? {
        guard id == .folio, isDark else { return nil }
        return Self.darkGrainEntry(for: self)?.tileImage
    }

    @MainActor
    var grainPatternColor: CGColor? {
        guard id == .folio else { return nil }
        return isDark ? Self.darkGrainEntry(for: self)?.patternColor : Self.folioGrainPatternColor
    }

    @MainActor
    private static func darkGrainEntry(for theme: WidgetTheme)
        -> (cgImage: CGImage, tileImage: Image, patternColor: CGColor)?
    {
        if let cached = darkGrainCache[theme.colors] { return cached }
        guard let cgImage = makeDarkPaperGrainCGImage(light: theme.chrome.fiberLight, shadow: theme.chrome.fiberShadow)
        else { return nil }
        let tile = Image(decorative: cgImage, scale: ThemeGrain.tileScale, orientation: .up)
        let size = NSSize(width: ThemeGrain.tilePoints, height: ThemeGrain.tilePoints)
        let pattern = NSColor(patternImage: NSImage(cgImage: cgImage, size: size)).cgColor
        let entry = (cgImage, tile, pattern)
        darkGrainCache[theme.colors] = entry
        return entry
    }

    private static func makeDarkPaperGrainCGImage(light: Color.Resolved, shadow: Color.Resolved) -> CGImage? {
        let side = 380
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))
        var seed: UInt64 = 3391
        func nextRandom() -> Double {
            seed = (seed * 16807) % 2_147_483_647
            return Double(seed) / 2_147_483_647.0
        }
        let lightR = CGFloat(light.red)
        let lightG = CGFloat(light.green)
        let lightB = CGFloat(light.blue)
        let shadowR = CGFloat(shadow.red)
        let shadowG = CGFloat(shadow.green)
        let shadowB = CGFloat(shadow.blue)
        if let base = ctx.data {
            let pixels = base.bindMemory(to: UInt8.self, capacity: side * side * 4)
            for idx in 0..<(side * side) {
                let sample = nextRandom()
                let isLight = sample > 0.5
                let strength = abs(sample - 0.5) * 2
                let alpha = strength * (isLight ? 0.085 : 0.14)
                let r = isLight ? lightR : shadowR
                let g = isLight ? lightG : shadowG
                let b = isLight ? lightB : shadowB
                let offset = idx * 4
                pixels[offset] = UInt8(min(255, max(0, (r * alpha * 255).rounded())))
                pixels[offset + 1] = UInt8(min(255, max(0, (g * alpha * 255).rounded())))
                pixels[offset + 2] = UInt8(min(255, max(0, (b * alpha * 255).rounded())))
                pixels[offset + 3] = UInt8(min(255, max(0, (alpha * 255).rounded())))
            }
        }
        let lightFiber = CGColor(
            colorSpace: space, components: [lightR, lightG, lightB, 0.14])
        let shadowFiber = CGColor(
            colorSpace: space, components: [shadowR, shadowG, shadowB, 0.24])
        for _ in 0..<7400 {
            let usesShadow = nextRandom() > 0.48
            let x = CGFloat(nextRandom() * Double(side))
            let y = CGFloat(nextRandom() * Double(side))
            let w = CGFloat(nextRandom() * 3.5)
            let h = CGFloat(nextRandom() * 1.7)
            if let fill = usesShadow ? shadowFiber : lightFiber {
                ctx.setFillColor(fill)
                ctx.fill(CGRect(x: x, y: y, width: w, height: h))
            }
        }
        return ctx.makeImage()
    }

    static func blend(_ from: NSColor, _ to: NSColor, fraction: CGFloat, appearance: NSAppearance) -> NSColor {
        var mixed = to
        appearance.performAsCurrentDrawingAppearance {
            guard let first = from.usingColorSpace(.sRGB), let second = to.usingColorSpace(.sRGB) else { return }
            mixed = NSColor(
                srgbRed: first.redComponent + (second.redComponent - first.redComponent) * fraction,
                green: first.greenComponent + (second.greenComponent - first.greenComponent) * fraction,
                blue: first.blueComponent + (second.blueComponent - first.blueComponent) * fraction,
                alpha: first.alphaComponent + (second.alphaComponent - first.alphaComponent) * fraction
            )
        }
        return mixed
    }
}

enum WidgetFontRole: Hashable, Sendable {
    case routeArrow
    case stopGlyph
    case compactCaps
    case claim
    case buttonIcon
    case dismissGlyph
    case badgeCount
    case routeLabel
    case detail
    case warningLabel
    case buttonLabel(bold: Bool)
    case compactLabel
    case controlGlyph
    case rowBody
    case percent
    case description
    case compactTitle
    case readout(size: CGFloat)
    case errorIcon(size: CGFloat)
    case approvalIcon
    case cardTitle
}

extension View {
    func widgetFont(_ role: WidgetFontRole) -> some View {
        let font: Font =
            switch role {
            case .routeArrow: .system(size: 9, weight: .semibold)
            case .stopGlyph: .system(size: 10, weight: .semibold)
            case .compactCaps: .system(size: 10.5, weight: .semibold)
            case .claim: .system(size: 11)
            case .buttonIcon, .routeLabel: .system(size: 11, weight: .medium)
            case .dismissGlyph: .system(size: 11, weight: .semibold)
            case .badgeCount: .system(size: 11, weight: .bold)
            case .detail: .system(size: 11.5)
            case .warningLabel: .system(size: 11.5, weight: .medium)
            case .buttonLabel(let bold): .system(size: 12, weight: bold ? .semibold : .medium)
            case .compactLabel, .controlGlyph: .system(size: 12, weight: .semibold)
            case .rowBody: .system(size: 12.5, weight: .medium)
            case .percent: .system(size: 12.5, weight: .semibold)
            case .description: .system(size: 13)
            case .compactTitle, .approvalIcon: .system(size: 13, weight: .semibold)
            case .readout(let size): .system(size: size, weight: .semibold)
            case .errorIcon(let size): .system(size: size, weight: .medium)
            case .cardTitle: .system(size: 13.5, weight: .semibold)
            }
        return self.font(font)
    }
}

@MainActor
@Observable
final class WidgetControlsGate {
    var isReady = true
}

extension EnvironmentValues {
    @Entry var widgetControlsReady = true
    @Entry var widgetTheme = WidgetTheme.prism
}
