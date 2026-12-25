import SwiftUI

struct ModalSheet<Content: View, Footer: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    var width: CGFloat = 440
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title)
                .textRole(.sectionTitle)
                .foregroundStyle(.ink(.heading))
            content()
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                footer()
            }
            .padding(.top, 4)
        }
        .padding(theme.id == .folio ? 26 : 22)
        .frame(width: width)
        .background { Surface(kind: .sheet) }
        .clipShape(RoundedRectangle(cornerRadius: theme.metrics.sheetRadius, style: .continuous))
    }
}
