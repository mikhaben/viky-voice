import SwiftUI

struct AppearanceSettingsView: MainWindowPage {
    static var pane: Pane { .appearance }

    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) var pageVisibility
    @AppStorage private var appTheme: AppTheme
    @AppStorage private var appearanceMode: AppearanceMode
    @AppStorage private var folioColorsRaw: String
    @AppStorage private var prismColorsRaw: String
    @AppStorage private var widgetStyle: WidgetStyle

    init(defaults: UserDefaults? = nil) {
        _appTheme = AppStorage(wrappedValue: SettingsDefaults.appTheme, SettingsKeys.appTheme, store: defaults)
        _appearanceMode = AppStorage(
            wrappedValue: SettingsDefaults.appearanceMode,
            SettingsKeys.appearanceMode,
            store: defaults
        )
        _folioColorsRaw = AppStorage(
            wrappedValue: SettingsDefaults.folioColors.rawValue,
            SettingsKeys.folioColors,
            store: defaults
        )
        _prismColorsRaw = AppStorage(
            wrappedValue: SettingsDefaults.prismColors.rawValue,
            SettingsKeys.prismColors,
            store: defaults
        )
        _widgetStyle = AppStorage(wrappedValue: SettingsDefaults.widgetStyle, SettingsKeys.widgetStyle, store: defaults)
    }

    private var activeColorsBinding: Binding<ThemeColors> {
        Binding(
            get: {
                let raw = appTheme == .folio ? folioColorsRaw : prismColorsRaw
                if let stored = ThemeColors(rawValue: raw), stored.theme == appTheme {
                    return stored
                }
                return appTheme.defaultColors
            },
            set: { updated in
                guard updated.theme == appTheme else { return }
                switch appTheme {
                case .folio: folioColorsRaw = updated.rawValue
                case .prism: prismColorsRaw = updated.rawValue
                }
            }
        )
    }

    func handlePageShown() {}

    var pageContent: some View {
        SettingsPane {
            SettingsCard {
                SettingRow("Theme") {
                    SegmentedControl(
                        options: AppTheme.allCases.map { ($0.label, $0) },
                        selection: $appTheme,
                        idPrefix: "theme"
                    )
                }
                RowDivider()
                SettingRow("Mode") {
                    SegmentedControl(
                        options: AppearanceMode.allCases.map { ($0.label, $0) },
                        selection: $appearanceMode,
                        idPrefix: "mode"
                    )
                }
                RowDivider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Colors")
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                    ThemeColorPicker(
                        options: appTheme.colorOptions,
                        selection: activeColorsBinding
                    )
                }
                .padding(.vertical, theme.metrics.rowVerticalPadding)
            }

            SettingsCard("Widget") {
                SettingRow("Widget style") {
                    SelectControl(
                        options: WidgetStyle.allCases.map { ($0.label, $0) },
                        selection: $widgetStyle,
                        minWidth: 204
                    ) { style in
                        WidgetStyleSwatch(style: style)
                    }
                }
                .onChange(of: widgetStyle) { _, _ in StatusWidgetController.shared.refreshStyle() }
            }
        }
    }
}
