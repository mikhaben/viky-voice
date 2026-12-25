import SwiftUI
import VikyEngineCore

enum MeetingSpeakerPalette {
    static let folioPairs: [ThemeColorPair] = [
        ThemeColorPair(light: ThemePalette.srgb(0x1A5C8A), dark: ThemePalette.srgb(0x94DCFF)),
        ThemeColorPair(light: ThemePalette.srgb(0x9D3052), dark: ThemePalette.srgb(0xFFB0C6)),
        ThemeColorPair(light: ThemePalette.srgb(0x1D6F48), dark: ThemePalette.srgb(0x8FE3BD)),
        ThemeColorPair(light: ThemePalette.srgb(0x8F5609), dark: ThemePalette.srgb(0xF7CD79)),
        ThemeColorPair(light: ThemePalette.srgb(0x0E666E), dark: ThemePalette.srgb(0x7EE0E5)),
        ThemeColorPair(light: ThemePalette.srgb(0x9C4418), dark: ThemePalette.srgb(0xFBB188)),
    ]

    static let prismPairs: [ThemeColorPair] = [
        ThemeColorPair(light: ThemePalette.srgb(0x126C8D), dark: ThemePalette.srgb(0x85D9FF)),
        ThemeColorPair(light: ThemePalette.srgb(0xAD455D), dark: ThemePalette.srgb(0xFFA7BE)),
        ThemeColorPair(light: ThemePalette.srgb(0x1A7851), dark: ThemePalette.srgb(0x89DFBC)),
        ThemeColorPair(light: ThemePalette.srgb(0x8A5A00), dark: ThemePalette.srgb(0xF0C06E)),
        ThemeColorPair(light: ThemePalette.srgb(0x0B6E75), dark: ThemePalette.srgb(0x6FD6DB)),
        ThemeColorPair(light: ThemePalette.srgb(0xA0481C), dark: ThemePalette.srgb(0xF0A57A)),
    ]

    static func colors(for theme: Theme, scheme: ColorScheme) -> [Color] {
        let pairs = theme.id == .folio ? folioPairs : prismPairs
        return pairs.map { Color($0.resolved(for: scheme)) }
    }

    static func systemSourceResolved(theme: Theme, scheme: ColorScheme) -> Color.Resolved {
        let pair = theme.id == .folio ? folioPairs[0] : prismPairs[0]
        return pair.resolved(for: scheme)
    }

    static func systemSourceColor(theme: Theme, scheme: ColorScheme) -> Color {
        Color(systemSourceResolved(theme: theme, scheme: scheme))
    }

    static func speakerColor(
        for row: MeetingLiveTranscript.Row,
        showsSpeakerLabels: Bool,
        theme: Theme,
        scheme: ColorScheme
    ) -> Color {
        if row.source == .microphone || row.speakerID == MeetingSpeakerProfile.selfID {
            return theme.color(.accent, for: scheme)
        }
        guard showsSpeakerLabels, row.kind == .labelled, let speakerID = row.speakerID else {
            return systemSourceColor(theme: theme, scheme: scheme)
        }
        let pairs = theme.id == .folio ? folioPairs : prismPairs
        let index = MeetingUIProjection.speakerTintIndex(for: speakerID, paletteCount: pairs.count)
        return Color(pairs[index].resolved(for: scheme))
    }
}
