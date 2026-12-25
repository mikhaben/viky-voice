enum AppTheme: String, CaseIterable, Identifiable, Hashable, Sendable {
    case folio
    case prism

    var id: Self { self }

    var label: String {
        switch self {
        case .folio: "Folio"
        case .prism: "Prism"
        }
    }

    var widgetFinish: WidgetFinish {
        switch self {
        case .folio: .ink
        case .prism: .glow
        }
    }
}
