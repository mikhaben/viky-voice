import SwiftUI

struct ThemeMotion: Sendable {
    enum Curve: Sendable {
        case quick
        case toggle
        case reveal
    }

    let quickDuration: Double
    let toggleDuration: Double
    let revealDuration: Double

    func animation(_ curve: Curve, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return switch curve {
        case .quick: .easeInOut(duration: quickDuration)
        case .toggle: .spring(duration: toggleDuration, bounce: 0.18)
        case .reveal: .easeOut(duration: revealDuration)
        }
    }

    static let folio = ThemeMotion(quickDuration: 0.15, toggleDuration: 0.22, revealDuration: 0.18)
    static let prism = ThemeMotion(quickDuration: 0.14, toggleDuration: 0.20, revealDuration: 0.16)
}
