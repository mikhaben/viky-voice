import SwiftUI

enum SurfaceKind: Sendable {
    case window
    case sidebar
    case page
    case card
    case well
    case menu
    case sheet
}

struct Surface: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let kind: SurfaceKind
    var cornerRadius: CGFloat?

    private var resolvedRadius: CGFloat {
        if let cornerRadius { return cornerRadius }
        return switch kind {
        case .window: theme.metrics.windowRadius
        case .sidebar: 0
        case .page: theme.metrics.pageRadius
        case .card: theme.metrics.cardRadius
        case .well: theme.metrics.fieldRadius
        case .menu: theme.metrics.menuRadius
        case .sheet: theme.metrics.sheetRadius
        }
    }

    var body: some View {
        switch theme.id {
        case .folio: folioSurface
        case .prism: prismSurface
        }
    }

    @ViewBuilder
    private var folioSurface: some View {
        let shape = RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
        switch kind {
        case .window:
            shape
                .fill(.fill(.window))
                .overlay {
                    shape.strokeBorder(.fill(.topHighlight), lineWidth: 1)
                        .mask(
                            LinearGradient(
                                colors: [.black, .clear], startPoint: .top, endPoint: .center
                            )
                        )
                }
                .overlay { shape.strokeBorder(.fill(.rim), lineWidth: theme.metrics.borderWidth) }
        case .sidebar:
            Color.clear
        case .page:
            shape
                .fill(.fill(.page))
                .shadow(
                    color: theme.color(.shadow, for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.62),
                    radius: 6, x: -1, y: 2
                )
                .overlay {
                    shape.strokeBorder(.fill(.topHighlight), lineWidth: 1)
                        .mask(
                            LinearGradient(
                                colors: [.black, .clear], startPoint: .top, endPoint: .center
                            )
                        )
                }
        case .card:
            shape
                .fill(.fill(.card))
                .shadow(
                    color: theme.color(.shadow, for: colorScheme).opacity(colorScheme == .dark ? 0.48 : 0.36),
                    radius: 4, x: 0, y: 2
                )
                .overlay {
                    if colorScheme == .dark {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    theme.color(.topHighlight, for: colorScheme).opacity(0.65),
                                    .clear,
                                    theme.color(.bottomEdge, for: colorScheme).opacity(0.55),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    }
                }
                .overlay { shape.strokeBorder(.fill(.rim), lineWidth: theme.metrics.borderWidth) }
        case .well:
            shape
                .fill(.fill(.well))
                .overlay { shape.strokeBorder(.fill(.divider), lineWidth: theme.metrics.borderWidth) }
        case .menu, .sheet:
            shape
                .fill(.fill(kind == .menu ? .menu : .sheet))
                .overlay { PaperGrainOverlay(opacity: 0.78).clipShape(shape) }
                .overlay {
                    shape.strokeBorder(.fill(.topHighlight), lineWidth: 1)
                        .mask(
                            LinearGradient(
                                colors: [.black, .clear], startPoint: .top, endPoint: .center
                            )
                        )
                }
                .overlay { shape.strokeBorder(.fill(.rim), lineWidth: theme.metrics.borderWidth) }
        }
    }

    @ViewBuilder
    private var prismSurface: some View {
        let shape = RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
        switch kind {
        case .window:
            ZStack {
                VisualEffectBackground(radius: resolvedRadius)
                shape.fill(.fill(.window))
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.fill(.rim), lineWidth: theme.metrics.borderWidth) }
            .overlay(alignment: .top) {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [theme.color(.topHighlight, for: colorScheme), .clear],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1.5
                    )
                    .mask(
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center)
                    )
            }
        case .sidebar:
            Color.clear
        case .page:
            Rectangle().fill(.fill(.page))
        case .card:
            shape
                .fill(.fill(.card))
                .overlay { shape.strokeBorder(.fill(.divider), lineWidth: theme.metrics.borderWidth) }
        case .well:
            shape
                .fill(.fill(.well))
                .overlay { shape.strokeBorder(.fill(.divider), lineWidth: theme.metrics.borderWidth) }
        case .menu, .sheet:
            shape
                .fill(.fill(kind == .menu ? .menu : .sheet))
                .overlay { shape.strokeBorder(.fill(.rim), lineWidth: theme.metrics.borderWidth) }
        }
    }
}
