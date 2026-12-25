enum ThemeColors: String, CaseIterable, Identifiable, Hashable, Sendable {
    case lilac
    case herbarium
    case carbon
    case quince
    case dusk
    case lagoon
    case flare
    case laser

    var id: Self { self }

    var theme: AppTheme {
        switch self {
        case .lilac, .herbarium, .carbon, .quince: .folio
        case .dusk, .lagoon, .flare, .laser: .prism
        }
    }

    var label: String {
        switch self {
        case .lilac: "Lilac"
        case .herbarium: "Herbarium"
        case .carbon: "Carbon"
        case .quince: "Quince"
        case .dusk: "Dusk"
        case .lagoon: "Lagoon"
        case .flare: "Flare"
        case .laser: "Laser"
        }
    }
}

extension AppTheme {
    var colorOptions: [ThemeColors] {
        ThemeColors.allCases.filter { $0.theme == self }
    }

    var defaultColors: ThemeColors {
        switch self {
        case .folio: SettingsDefaults.folioColors
        case .prism: SettingsDefaults.prismColors
        }
    }

    var colorsKey: String {
        switch self {
        case .folio: SettingsKeys.folioColors
        case .prism: SettingsKeys.prismColors
        }
    }
}
