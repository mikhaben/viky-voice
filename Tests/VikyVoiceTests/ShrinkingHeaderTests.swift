import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite("Page header shrinks with scrolling")
struct ShrinkingHeaderTests {
    @Observable
    final class HeaderProbe {
        @ObservationIgnored var height: CGFloat = 0
        @ObservationIgnored var closeSize: CGSize = .zero
        @ObservationIgnored var titleWidth: CGFloat = 0
    }

    @Test("scrolling down compacts the title and its space, the top restores them", arguments: AppTheme.allCases)
    func followsScroll(id: AppTheme) async throws {
        let theme = Theme.named(id)
        let probe = HeaderProbe()
        let window = mount(probe, theme: theme, contentHeight: 1600)
        defer { window.close() }
        let scroll = try #require(scrollView(in: window.contentView))
        #expect(await settles { probe.height == theme.metrics.headerHeight && probe.titleWidth > 0 })
        let fullTitle = probe.titleWidth
        let closeSize = probe.closeSize

        move(scroll, to: 400)
        #expect(await settles { probe.height == theme.metrics.compactHeaderHeight })
        #expect(abs(probe.titleWidth - fullTitle * theme.metrics.compactTitleScale) < 1)
        #expect(probe.closeSize == closeSize)
        #expect(scroll.contentView.bounds.minY == 400)

        move(scroll, to: 0)
        #expect(await settles { probe.height == theme.metrics.headerHeight })
        #expect(abs(probe.titleWidth - fullTitle) < 1)
    }

    @Test("a page that fits keeps its full header")
    func shortPage() async throws {
        let theme = Theme.folio
        let probe = HeaderProbe()
        let window = mount(probe, theme: theme, contentHeight: 120)
        defer { window.close() }
        let scroll = try #require(scrollView(in: window.contentView))
        #expect(await settles { probe.height == theme.metrics.headerHeight })
        let document = try #require(scroll.documentView)
        #expect(document.frame.height <= scroll.contentView.bounds.height)
    }

    @Test("an icon beside the title sits on the middle of its lowercase letters", arguments: AppTheme.allCases, [0, 1])
    func titleIconIsCentered(id: AppTheme, shrink: CGFloat) throws {
        let theme = Theme.named(id)
        let letters = try inkMiddle(
            of: ShrinkingTitle(text: "xxx").frame(height: 60), theme: theme, shrink: shrink)
        let icon = try inkMiddle(
            of: IconButton(
                systemName: "square.fill", accessibilityLabel: "Icon", size: 28, iconSize: 13, tint: .danger
            ) {}
            .centeredOnTitle().frame(height: 60), theme: theme, shrink: shrink)
        #expect(abs(letters - icon) <= 0.75)
    }

    private func inkMiddle(of view: some View, theme: Theme, shrink: CGFloat) throws -> CGFloat {
        let scale: CGFloat = 4
        let renderer = ImageRenderer(
            content: view.environment(\.headerShrink, shrink).themed(theme, colorScheme: .light))
        renderer.scale = scale
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let rows = (0..<bitmap.pixelsHigh).filter { y in
            (0..<bitmap.pixelsWide).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        return CGFloat(first + last + 1) / 2 / scale
    }

    private func mount(_ probe: HeaderProbe, theme: Theme, contentHeight: CGFloat) -> NSWindow {
        let view = ShrinkingHeaderScroll {
            HStack {
                ShrinkingTitle(text: "General")
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: {
                        probe.titleWidth = $0
                    }
                Spacer()
                IconButton(
                    systemName: "xmark", accessibilityLabel: "Close window", filled: true,
                    size: theme.metrics.closeButtonSize, iconSize: 12
                ) {}
                .onGeometryChange(for: CGSize.self) {
                    $0.size
                } action: {
                    probe.closeSize = $0
                }
            }
            .frame(maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                probe.height = $0
            }
        } content: {
            Color.clear.frame(height: contentHeight)
        }
        .themed(theme, colorScheme: .light)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        return window
    }

    private func move(_ scroll: NSScrollView, to offset: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private func turnRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    private func settles(_ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < end else { return false }
            turnRunLoop()
            await Task.yield()
        }
        return true
    }
}
