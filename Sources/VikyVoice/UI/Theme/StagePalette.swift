import SwiftUI

enum StageRole: CaseIterable, Hashable, Sendable {
    case stage
    case ink
    case text
    case label
    case unsaid
    case fill
    case onFill
    case control
    case controlHover
    case divider
    case danger
    case card
    case cardInk
    case cardText
    case cardLabel
    case cardControl
    case cardDivider
    case cardDanger
    case rim
    case shadow
}

struct StagePalette: Equatable, Sendable {
    private let colors: [StageRole: Color.Resolved]
    let isDark: Bool

    init(theme: Theme, scheme: ColorScheme) {
        func fill(_ role: FillRole) -> Color.Resolved { theme.palette.fill(role, for: scheme) }
        func ink(_ role: InkRole) -> Color.Resolved { theme.palette.ink(role, for: scheme) }
        let base: Float = scheme == .dark ? 0 : 1
        let paper = Color.Resolved(colorSpace: .sRGB, red: base, green: base, blue: base, opacity: 1)
        let window = fill(.window).over(paper)
        let stage = fill(.stage).over(window)
        let accent = ink(.stageAccent).over(stage)
        let text = ink(.onStage).over(stage)
        let card = fill(.card).over(fill(.page).over(window))
        let accentFill = fill(.accentFill).over(stage)
        let fillIsLost = accentFill.contrast(with: stage) < 2
        isDark = scheme == .dark
        colors = [
            .stage: stage,
            .ink: accent,
            .text: text,
            .label: text.mixed(with: stage, keeping: 4.5, against: stage),
            .unsaid: accent.mixed(with: stage, by: scheme == .dark ? 0.48 : 0.62),
            .fill: fillIsLost ? text : accentFill,
            .onFill: fillIsLost ? stage : ink(.onAccent).over(accentFill),
            .control: accent.mixed(with: stage, by: 0.89),
            .controlHover: accent.mixed(with: stage, by: 0.81),
            .divider: accent.withOpacity(0.2),
            .danger: ink(.danger).over(stage).moved(toward: text, until: 4.5, against: stage),
            .card: card,
            .cardInk: ink(.heading).over(card),
            .cardText: ink(.title).over(card),
            .cardLabel: ink(.label).over(card),
            .cardControl: fill(.control).over(card),
            .cardDivider: fill(.divider),
            .cardDanger: ink(.danger).over(card),
            .rim: fill(.rim),
            .shadow: fill(.shadow),
        ]
    }

    subscript(_ role: StageRole) -> Color { Color(resolved(role)) }

    func resolved(_ role: StageRole) -> Color.Resolved {
        colors[role] ?? Color.Resolved(colorSpace: .sRGB, red: 0, green: 0, blue: 0, opacity: 1)
    }
}

extension Color.Resolved {
    func over(_ base: Color.Resolved) -> Color.Resolved {
        mix(base, by: 1 - opacity)
    }

    func mixed(with other: Color.Resolved, by amount: Float) -> Color.Resolved {
        mix(other, by: amount)
    }

    func mixed(with other: Color.Resolved, keeping ratio: Double, against surface: Color.Resolved) -> Color.Resolved {
        for amount in stride(from: Float(0.2), to: 0, by: -0.02) {
            let candidate = mix(other, by: amount)
            if candidate.contrast(with: surface) >= ratio { return candidate }
        }
        return self
    }

    func moved(toward other: Color.Resolved, until ratio: Double, against surface: Color.Resolved) -> Color.Resolved {
        for amount in stride(from: Float(0), through: 1, by: 0.05) {
            let candidate = mix(other, by: amount)
            if candidate.contrast(with: surface) >= ratio { return candidate }
        }
        return other
    }

    func withOpacity(_ opacity: Float) -> Color.Resolved {
        Color.Resolved(colorSpace: .sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }

    func contrast(with other: Color.Resolved) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private var luminance: Double {
        0.2126 * Double(linearRed) + 0.7152 * Double(linearGreen) + 0.0722 * Double(linearBlue)
    }

    private func mix(_ other: Color.Resolved, by amount: Float) -> Color.Resolved {
        let kept = 1 - amount
        return Color.Resolved(
            colorSpace: .sRGB,
            red: red * kept + other.red * amount,
            green: green * kept + other.green * amount,
            blue: blue * kept + other.blue * amount,
            opacity: 1)
    }
}

extension EnvironmentValues {
    @Entry var stage = StagePalette(theme: .folio, scheme: .light)
    @Entry var stageUnit: CGFloat = 1
}
