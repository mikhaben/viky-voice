import Foundation

enum LibraryViewMode: String, CaseIterable, Identifiable, Hashable {
    case list, grid
    var id: Self { self }
    var icon: String {
        switch self {
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        }
    }
}
