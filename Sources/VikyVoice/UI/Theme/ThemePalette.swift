import AppKit
import SwiftUI

enum InkRole: Hashable, Sendable {
    case heading
    case title
    case label
    case faint
    case accent
    case onAccent
    case sidebarLabel
    case sidebarBrand
    case onSidebarSelected
    case danger
    case success
    case warning
    case onStage
    case stageAccent
    case sidebarDanger
}

enum FillRole: Hashable, Sendable {
    case window
    case sidebar
    case page
    case card
    case sheet
    case menu
    case well
    case control
    case controlHover
    case selected
    case selectedHover
    case sidebarSelected
    case selectedRim
    case accentFill
    case sidebarHover
    case divider
    case rim
    case closeFill
    case badgeFill
    case dangerFill
    case dangerHover
    case errorFill
    case warningFill
    case successFill
    case trackOff
    case trackOffHover
    case trackOn
    case thumb
    case thumbOn
    case focusRing
    case topHighlight
    case bottomEdge
    case shadow
    case scrim
    case stage
}

struct ThemeColorPair: Sendable {
    let light: Color.Resolved
    let dark: Color.Resolved

    func resolved(for scheme: ColorScheme) -> Color.Resolved {
        switch scheme {
        case .light: light
        case .dark: dark
        @unknown default: light
        }
    }

    func resolved(for appearance: NSAppearance?) -> Color.Resolved {
        let isDark = appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark ? dark : light
    }
}

struct ThemeLogoFilter: Equatable, Hashable, Sendable {
    let hueDegrees: Double
    let saturation: Double
    let brightness: Double

    static let identity = ThemeLogoFilter(hueDegrees: 0, saturation: 1, brightness: 1)

    init(hueDegrees: Double = 0, saturation: Double = 1, brightness: Double = 1) {
        self.hueDegrees = hueDegrees
        self.saturation = saturation
        self.brightness = brightness
    }
}

struct ThemeLogoFilterPair: Sendable {
    let light: ThemeLogoFilter
    let dark: ThemeLogoFilter

    init(light: ThemeLogoFilter = .identity, dark: ThemeLogoFilter = .identity) {
        self.light = light
        self.dark = dark
    }

    func resolved(for scheme: ColorScheme) -> ThemeLogoFilter {
        switch scheme {
        case .light: light
        case .dark: dark
        @unknown default: light
        }
    }
}

struct ThemePalette: Sendable {
    let heading: ThemeColorPair
    let title: ThemeColorPair
    let label: ThemeColorPair
    let faint: ThemeColorPair
    let accent: ThemeColorPair
    let onAccent: ThemeColorPair
    let sidebarLabel: ThemeColorPair
    let sidebarBrand: ThemeColorPair
    let onSidebarSelected: ThemeColorPair
    let danger: ThemeColorPair
    let success: ThemeColorPair
    let warning: ThemeColorPair
    let onStage: ThemeColorPair
    let stageAccent: ThemeColorPair
    let sidebarDanger: ThemeColorPair

    let window: ThemeColorPair
    let sidebar: ThemeColorPair
    let page: ThemeColorPair
    let card: ThemeColorPair
    let sheet: ThemeColorPair
    let menu: ThemeColorPair
    let well: ThemeColorPair
    let control: ThemeColorPair
    let controlHover: ThemeColorPair
    let selected: ThemeColorPair
    let selectedHover: ThemeColorPair
    let sidebarSelected: ThemeColorPair
    let selectedRim: ThemeColorPair
    let accentFill: ThemeColorPair
    let sidebarHover: ThemeColorPair
    let divider: ThemeColorPair
    let rim: ThemeColorPair
    let closeFill: ThemeColorPair
    let badgeFill: ThemeColorPair
    let dangerFill: ThemeColorPair
    let dangerHover: ThemeColorPair
    let errorFill: ThemeColorPair
    let warningFill: ThemeColorPair
    let successFill: ThemeColorPair
    let trackOff: ThemeColorPair
    let trackOffHover: ThemeColorPair
    let trackOn: ThemeColorPair
    let thumb: ThemeColorPair
    let thumbOn: ThemeColorPair
    let focusRing: ThemeColorPair
    let topHighlight: ThemeColorPair
    let bottomEdge: ThemeColorPair
    let shadow: ThemeColorPair
    let scrim: ThemeColorPair
    let stage: ThemeColorPair

    let logoFilter: ThemeLogoFilterPair

    func pair(for role: InkRole) -> ThemeColorPair {
        switch role {
        case .heading: heading
        case .title: title
        case .label: label
        case .faint: faint
        case .accent: accent
        case .onAccent: onAccent
        case .sidebarLabel: sidebarLabel
        case .sidebarBrand: sidebarBrand
        case .onSidebarSelected: onSidebarSelected
        case .danger: danger
        case .success: success
        case .warning: warning
        case .onStage: onStage
        case .stageAccent: stageAccent
        case .sidebarDanger: sidebarDanger
        }
    }

    func pair(for role: FillRole) -> ThemeColorPair {
        switch role {
        case .window: window
        case .sidebar: sidebar
        case .page: page
        case .card: card
        case .sheet: sheet
        case .menu: menu
        case .well: well
        case .control: control
        case .controlHover: controlHover
        case .selected: selected
        case .selectedHover: selectedHover
        case .sidebarSelected: sidebarSelected
        case .selectedRim: selectedRim
        case .accentFill: accentFill
        case .sidebarHover: sidebarHover
        case .divider: divider
        case .rim: rim
        case .closeFill: closeFill
        case .badgeFill: badgeFill
        case .dangerFill: dangerFill
        case .dangerHover: dangerHover
        case .errorFill: errorFill
        case .warningFill: warningFill
        case .successFill: successFill
        case .trackOff: trackOff
        case .trackOffHover: trackOffHover
        case .trackOn: trackOn
        case .thumb: thumb
        case .thumbOn: thumbOn
        case .focusRing: focusRing
        case .topHighlight: topHighlight
        case .bottomEdge: bottomEdge
        case .shadow: shadow
        case .scrim: scrim
        case .stage: stage
        }
    }

    func ink(_ role: InkRole, for scheme: ColorScheme) -> Color.Resolved {
        pair(for: role).resolved(for: scheme)
    }

    func fill(_ role: FillRole, for scheme: ColorScheme) -> Color.Resolved {
        pair(for: role).resolved(for: scheme)
    }

    static func srgb(_ hex: UInt32, alpha: Float = 1) -> Color.Resolved {
        Color.Resolved(
            colorSpace: .sRGB,
            red: Float((hex >> 16) & 0xFF) / 255,
            green: Float((hex >> 8) & 0xFF) / 255,
            blue: Float(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    static let clear = Color.Resolved(colorSpace: .sRGB, red: 0, green: 0, blue: 0, opacity: 0)

    static let folio = folioLilac

    static func named(_ colors: ThemeColors) -> ThemePalette {
        switch colors {
        case .lilac: .folioLilac
        case .herbarium: .folioHerbarium
        case .carbon: .folioCarbon
        case .quince: .folioQuince
        case .dusk: .prismDusk
        case .lagoon: .prismLagoon
        case .flare: .prismFlare
        case .laser: .prismLaser
        }
    }
}

struct ThemeInk: ShapeStyle {
    let role: InkRole

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        environment.theme.palette.ink(role, for: environment.colorScheme)
    }
}

struct ThemeFill: ShapeStyle {
    let role: FillRole

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        environment.theme.palette.fill(role, for: environment.colorScheme)
    }
}

extension ShapeStyle where Self == ThemeInk {
    static func ink(_ role: InkRole) -> ThemeInk { ThemeInk(role: role) }
}

extension ShapeStyle where Self == ThemeFill {
    static func fill(_ role: FillRole) -> ThemeFill { ThemeFill(role: role) }
}
