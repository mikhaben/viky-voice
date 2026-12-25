import SwiftUI

extension EnvironmentValues {
    @Entry var headerShrink: CGFloat = 0
}

struct ShrinkingHeaderScroll<Header: View, Content: View>: View {
    @Environment(\.theme) private var theme
    @State private var shrink: CGFloat = 0
    private let header: Header
    private let content: Content

    init(@ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
        self.header = header()
        self.content = content()
    }

    var body: some View {
        let full = theme.metrics.headerHeight
        let travel = full - theme.metrics.compactHeaderHeight
        let height = full - travel * shrink
        ZStack(alignment: .top) {
            ScrollView {
                content.padding(.top, full)
            }
            .contentMargins(.top, full, for: .scrollIndicators)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(max((geometry.contentOffset.y + geometry.contentInsets.top) / travel, 0), 1)
            } action: { _, updated in
                shrink = updated
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(BelowHeader(height: height))
            header
                .environment(\.headerShrink, shrink)
                .frame(height: height)
        }
        .onPageHidden {
            if shrink != 0 { shrink = 0 }
        }
    }
}

private struct BelowHeader: Shape {
    let height: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.divided(atDistance: height, from: .minYEdge).remainder)
    }
}

struct ShrinkingTitle: View {
    @Environment(\.theme) private var theme
    @Environment(\.headerShrink) private var shrink
    let text: String

    var body: some View {
        let scale = 1 - (1 - theme.metrics.compactTitleScale) * shrink
        ScaledFootprint(scale: scale) {
            Text(text)
                .textRole(.windowTitle)
                .foregroundStyle(.ink(.heading))
                .lineLimit(1)
                .scaleEffect(scale, anchor: .leading)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func centeredOnTitle() -> some View {
        modifier(TitleCenterModifier())
    }
}

private struct TitleCenterModifier: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.headerShrink) private var shrink

    func body(content: Content) -> some View {
        let font = theme.type.spec(for: .windowTitle).nsFont
        let scale = 1 - (1 - theme.metrics.compactTitleScale) * shrink
        content.offset(y: (font.capHeight - font.xHeight) / 2 * scale)
    }
}

private struct ScaledFootprint: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }
}
