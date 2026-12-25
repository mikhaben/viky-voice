import AppKit
import Foundation
import SwiftUI
import Testing

@testable import VikyVoice

@Suite("Viky Voice pane and sidebar", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
@MainActor
struct VikyVoicePaneTests {
    @Test("the bottom tile's pane is titled Viky Voice and has no row in the sidebar lists")
    func paneHasNoSidebarRow() {
        #expect(Pane.about.title == "Viky Voice")
        #expect(!Pane.settings.contains(.about))
        #expect(!Pane.library.contains(.about))
    }

    @Test("the app and the release script use one update feed address")
    func updateFeedAddressMatches() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let build = try String(contentsOf: repoRoot.appending(path: "build.sh"), encoding: .utf8)
        let release = try String(contentsOf: repoRoot.appending(path: "scripts/release.sh"), encoding: .utf8)
        let address = try #require(
            release.firstMatch(of: /PRODUCTION_FEED_URL="(https:[^"]+)"/).map { String($0.output.1) })
        #expect(build.contains("SPARKLE_FEED_URL:-\(address)}"))
    }

    @Test("page, card and sidebar text pairs meet WCAG 4.5:1 contrast across all sixteen looks")
    func contrastMeetsFourPointFiveInAllSixteenLooks() {
        let minimumRatio = 4.5
        for colors in ThemeColors.allCases {
            let theme = Theme.named(colors)
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                let p = theme.palette
                let backdrop = Self.desktopBackdrop(for: colors, scheme: scheme)
                let windowBg = Self.composite(p.fill(.window, for: scheme), over: backdrop)
                let pageBg = Self.composite(p.fill(.page, for: scheme), over: windowBg)
                let cardBg = Self.composite(p.fill(.card, for: scheme), over: pageBg)
                let sidebarBg = Self.composite(p.fill(.sidebar, for: scheme), over: windowBg)
                let accentFillBg = Self.composite(p.fill(.accentFill, for: scheme), over: pageBg)
                let selectedBg = Self.composite(p.fill(.selected, for: scheme), over: pageBg)

                let pairs: [(String, Color.Resolved, Color.Resolved)] = [
                    ("accent on page", p.ink(.accent, for: scheme), pageBg),
                    ("title on page", p.ink(.title, for: scheme), pageBg),
                    ("label on page", p.ink(.label, for: scheme), pageBg),
                    ("title on card", p.ink(.title, for: scheme), cardBg),
                    ("label on card", p.ink(.label, for: scheme), cardBg),
                    ("onAccent on accentFill", p.ink(.onAccent, for: scheme), accentFillBg),
                    (
                        "selected segment label",
                        theme.id == .folio ? p.ink(.accent, for: scheme) : p.ink(.title, for: scheme),
                        theme.id == .folio ? cardBg : selectedBg
                    ),
                    ("sidebarBrand on sidebar", p.ink(.sidebarBrand, for: scheme), sidebarBg),
                    ("sidebarLabel on sidebar", p.ink(.sidebarLabel, for: scheme), sidebarBg),
                    ("sidebarDanger on sidebar", p.ink(.sidebarDanger, for: scheme), sidebarBg),
                ]

                for (name, fg, bg) in pairs {
                    let ratio = Self.contrastRatio(foreground: Self.composite(fg, over: bg), background: bg)
                    #expect(
                        ratio >= minimumRatio,
                        "\(colors.rawValue) \(scheme) failed contrast for \(name): \(String(format: "%.2f", ratio)) < 4.5"
                    )
                }
            }
        }
    }

    private static func desktopBackdrop(for colors: ThemeColors, scheme: ColorScheme) -> Color.Resolved {
        let dark = scheme == .dark
        return switch (colors, dark) {
        case (.lilac, false): ThemePalette.srgb(0xE6E0E3)
        case (.lilac, true): ThemePalette.srgb(0x362B38)
        case (.herbarium, false): ThemePalette.srgb(0xCCD1BF)
        case (.herbarium, true): ThemePalette.srgb(0x24302B)
        case (.carbon, false): ThemePalette.srgb(0xC2D1E0)
        case (.carbon, true): ThemePalette.srgb(0x14213B)
        case (.quince, false): ThemePalette.srgb(0xE8BD8F)
        case (.quince, true): ThemePalette.srgb(0x4D1F21)
        case (.dusk, false): ThemePalette.srgb(0x9EB0CC)
        case (.dusk, true): ThemePalette.srgb(0x29304D)
        case (.lagoon, false): ThemePalette.srgb(0x8FDBDE)
        case (.lagoon, true): ThemePalette.srgb(0x0A3852)
        case (.flare, false): ThemePalette.srgb(0xF5BF8F)
        case (.flare, true): ThemePalette.srgb(0x592138)
        case (.laser, false): ThemePalette.srgb(0xE0F2C2)
        case (.laser, true): ThemePalette.srgb(0x292136)
        }
    }

    private static func composite(_ fg: Color.Resolved, over bg: Color.Resolved) -> Color.Resolved {
        let a = max(0, min(1, fg.opacity))
        return Color.Resolved(
            colorSpace: .sRGB,
            red: fg.red * a + bg.red * (1 - a),
            green: fg.green * a + bg.green * (1 - a),
            blue: fg.blue * a + bg.blue * (1 - a),
            opacity: 1
        )
    }

    private static func relativeLuminance(_ c: Color.Resolved) -> Double {
        func linear(_ value: Float) -> Double {
            let v = max(0, min(1, Double(value)))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    @Test("sidebar shows every row at default size and scrolls MCP Server into view at minimum size")
    func sidebarShowsAllRowsAtDefaultSizeAndScrollsSelectedRowAtMinimumSize() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        for theme in [AppTheme.folio, .prism] {
            let defaults = SettingsPreferences.defaults
            defaults.set(theme.rawValue, forKey: SettingsKeys.appTheme)
            let fixture = try await NavigationPinFixture(size: WindowManager.defaultSize)
            defer { fixture.tearDown() }

            let defaultSidebar = try #require(
                fixture.scrollViews().first { $0.frame.width <= 260 }
            )
            #expect(fixture.travel(defaultSidebar) <= 1, "sidebar overflowed at default size in \(theme.rawValue)")

            let minFixture = try await NavigationPinFixture(size: WindowManager.minimumSize)
            defer { minFixture.tearDown() }
            await minFixture.select(.mcp)
            let scrolledToBottom = await minFixture.waitUntil(seconds: 2) {
                guard let sidebar = minFixture.scrollViews().first(where: { $0.frame.width <= 260 }) else {
                    return false
                }
                let travel = minFixture.travel(sidebar)
                guard travel > 1 else { return true }
                return sidebar.contentView.bounds.minY >= travel - 24
            }
            #expect(scrolledToBottom, "sidebar did not scroll MCP Server into view in \(theme.rawValue)")
        }
    }

    private static func contrastRatio(foreground: Color.Resolved, background: Color.Resolved) -> Double {
        let l1 = relativeLuminance(foreground)
        let l2 = relativeLuminance(background)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
