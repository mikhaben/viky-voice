import SwiftUI

struct StudioView: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            if !model.isComparing {
                StyleShelf(model: model).padding(.top, 6)
            }
            Stage(model: model)
            ControlDeck(model: model)
        }
        .background { StageLight(model: model).ignoresSafeArea() }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("Theme", selection: $model.theme) {
                    ForEach(AppTheme.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Colors", selection: $model.colors) {
                    ForEach(model.theme.colorOptions) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                Toggle("Compare", systemImage: "square.grid.2x2", isOn: $model.isComparing)
                Toggle("Actual size", systemImage: "1.magnifyingglass", isOn: $model.isActualSize)
                Toggle("Light", systemImage: "sun.max", isOn: $model.isDark.inverted)
                Toggle("Float on desktop", systemImage: "macwindow.on.rectangle", isOn: $model.isFloating)
            }
        }
        .labelStyle(.titleAndIcon)
        .tint(Color(nsColor: .systemGray))
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .preferredColorScheme(model.isDark ? .dark : .light)
        .frame(minWidth: 1080, minHeight: 700)
    }
}

extension Binding where Value == Bool {
    fileprivate var inverted: Binding<Bool> {
        Binding {
            !wrappedValue
        } set: {
            wrappedValue = !$0
        }
    }
}

private struct StyleShelf: View {
    let model: StudioModel

    var body: some View {
        HStack(spacing: 12) {
            ForEach(WidgetStyle.allCases) { style in
                Button {
                    model.show(style)
                } label: {
                    VStack(spacing: 8) {
                        StylePortrait(style: style, widgetTheme: model.widgetTheme)
                            .allowsHitTesting(false)
                            .frame(width: style.widgetSize.width * 1.25, height: style.widgetSize.height * 1.25)
                            .frame(height: 56)
                        Text(style.label).font(.system(size: 13, weight: .medium))
                    }
                    .frame(width: 148, height: 98)
                }
                .buttonStyle(TileStyle(isSelected: model.style == style, radius: 16))
                .accessibilityAddTraits(model.style == style ? .isSelected : [])
            }
        }
    }
}

private struct StylePortrait: NSViewRepresentable {
    let style: WidgetStyle
    let widgetTheme: WidgetTheme

    private static let softVoice: Float = -32

    func makeNSView(context: Context) -> WidgetLens {
        let lens = WidgetLens(style: style, density: 1, theme: widgetTheme)
        lens.motionView.update(WidgetAnimationInput(state: .recording) { Self.softVoice })
        return lens
    }

    func updateNSView(_ lens: WidgetLens, context: Context) {
        lens.motionView.setTheme(widgetTheme)
    }
}

private struct Stage: View {
    let model: StudioModel

    private var largestZoom: CGFloat {
        if model.isActualSize { return 1 }
        return model.card == nil || model.card?.compactLabelWidth != nil ? 6 : 2.4
    }

    var body: some View {
        Group {
            if model.isComparing, model.showsAnimation {
                ComparisonStage(model: model, largestZoom: 4)
                    .padding(.bottom, 16)
            } else {
                WidgetStageView(
                    model: model,
                    look: WidgetFace.Look(
                        widgetTheme: model.widgetTheme, style: model.style, scene: model.scene, card: model.card,
                        replays: model.replays),
                    zoom: largestZoom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ComparisonStage: View {
    private static let rows: [[WidgetStyle]] = [[.fluid, .matrix, .ember], [.voiceBars, .voiceWave]]

    let model: StudioModel
    let largestZoom: CGFloat
    @State private var fits: [WidgetStyle: CGFloat] = [:]

    var body: some View {
        GeometryReader { space in
            VStack(spacing: 8) {
                ForEach(Self.rows, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(row) { style in
                            entry(style).frame(width: (space.size.width - 48) / 3)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sharedZoom: CGFloat { min(largestZoom, fits.values.min() ?? largestZoom) }

    private func entry(_ style: WidgetStyle) -> some View {
        VStack(spacing: 0) {
            WidgetStageView(
                model: model,
                look: WidgetFace.Look(
                    widgetTheme: model.widgetTheme, style: style, scene: model.scene, card: model.card,
                    replays: model.replays),
                zoom: sharedZoom, onFit: { fits[style] = $0 })
            Button(style.label) { model.show(style) }
                .buttonStyle(QuietTextStyle())
        }
    }
}

private struct StageLight: View {
    let model: StudioModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LinearGradient(colors: room, startPoint: .top, endPoint: .bottom)
            EllipticalGradient(
                colors: [lamp, .clear], center: UnitPoint(x: 0.5, y: 0.4), startRadiusFraction: 0,
                endRadiusFraction: 0.5)
            EllipticalGradient(
                colors: [glow.opacity(model.isDark ? 0.2 : 0.16), .clear], center: UnitPoint(x: 0.5, y: 0.46),
                startRadiusFraction: 0, endRadiusFraction: 0.34
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: model.scene)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: model.style)
            if let grain = Self.grain {
                Image(decorative: grain, scale: 2).resizable(resizingMode: .tile).opacity(0.035)
            }
        }
    }

    private var glow: Color {
        guard !model.isComparing else { return .clear }
        let color = model.widgetTheme.motionColors.color(for: model.scene.state, style: model.style)
        return Color(nsColor: color.nsColor)
    }

    private var room: [Color] {
        if model.theme == .folio {
            return model.isDark
                ? [Color(ThemePalette.srgb(0x221C28)), Color(ThemePalette.srgb(0x16121C))]
                : [Color(ThemePalette.srgb(0xE8E1E7)), Color(ThemePalette.srgb(0xDCD5DD))]
        }
        return model.isDark
            ? [Color(white: 0.085), Color(white: 0.045)] : [Color(white: 0.96), Color(white: 0.9)]
    }

    private var lamp: Color {
        if model.theme == .folio {
            return model.isDark
                ? Color(ThemePalette.srgb(0x3F3347, alpha: 0.72))
                : Color(ThemePalette.srgb(0xF6F0EC, alpha: 0.85))
        }
        return model.isDark
            ? Color(.sRGB, red: 0.40, green: 0.39, blue: 0.40, opacity: 0.72) : Color(white: 1, opacity: 0.9)
    }

    private static let grain: CGImage? = {
        let side = 256
        var random = SystemRandomNumberGenerator()
        let pixels = Data((0..<side * side).map { _ in UInt8.random(in: 0...255, using: &random) })
        return CGDataProvider(data: pixels as CFData).flatMap {
            CGImage(
                width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: $0, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)
        }
    }()
}
