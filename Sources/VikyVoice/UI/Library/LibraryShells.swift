import Foundation
import SwiftUI

private func libraryGridColumns() -> [GridItem] {
    [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
}

struct LibraryCard<Content: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isActive = false
    var onDoubleClick: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content
    @State private var hovering = false

    private var cornerRadius: CGFloat { theme.metrics.compactCardRadius }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let card = content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(theme.id == .folio ? 15 : 13)
            .background {
                if theme.id == .prism && isActive {
                    Surface(kind: .card, cornerRadius: cornerRadius)
                        .shadow(
                            color: theme.color(.accentFill, for: colorScheme).opacity(0.22),
                            radius: 8
                        )
                } else {
                    Surface(kind: .card, cornerRadius: cornerRadius)
                }
            }
            .clipShape(shape)
            .overlay {
                if isActive {
                    shape.strokeBorder(
                        theme.id == .folio
                            ? theme.color(.accent, for: colorScheme)
                            : theme.color(.accentFill, for: colorScheme).opacity(0.7),
                        lineWidth: 1.5
                    )
                } else if hovering && onDoubleClick != nil {
                    shape.strokeBorder(.fill(.rim), lineWidth: 1)
                }
            }
            .contentShape(shape)

        if let onDoubleClick {
            card
                .pointerOnHover { hovering = $0 }
                .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
                .onTapGesture(count: 2, perform: onDoubleClick)
        } else {
            card
        }
    }
}

struct LibraryRow<Content: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    var isActive = false
    @ViewBuilder var content: () -> Content

    private var cornerRadius: CGFloat { theme.metrics.compactCardRadius }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .padding(.vertical, theme.id == .folio ? 12 : 11)
            .padding(.horizontal, theme.id == .folio ? 16 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if theme.id == .prism && isActive {
                    Surface(kind: .card, cornerRadius: cornerRadius)
                        .shadow(
                            color: theme.color(.accentFill, for: colorScheme).opacity(0.22),
                            radius: 8
                        )
                } else {
                    Surface(kind: .card, cornerRadius: cornerRadius)
                }
            }
            .clipShape(shape)
            .overlay {
                if isActive {
                    shape.strokeBorder(
                        theme.id == .folio
                            ? theme.color(.accent, for: colorScheme)
                            : theme.color(.accentFill, for: colorScheme).opacity(0.7),
                        lineWidth: 1.5
                    )
                }
            }
    }
}

struct LibraryHistoryTextBlock<Content: View, MetadataTrailing: View>: View {
    let metadata: String
    var pushesMetadataToBottom = false
    @ViewBuilder let content: () -> Content
    @ViewBuilder let metadataTrailing: () -> MetadataTrailing

    var body: some View {
        VStack(alignment: .leading, spacing: pushesMetadataToBottom ? 0 : 4) {
            content()
            if pushesMetadataToBottom { Spacer(minLength: 4) }
            HStack(spacing: 8) {
                Text(metadata)
                    .textRole(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.ink(.faint))
                    .lineLimit(1)
                metadataTrailing()
            }
        }
        .frame(
            maxHeight: pushesMetadataToBottom ? .infinity : nil,
            alignment: .topLeading)
    }
}

extension LibraryHistoryTextBlock where MetadataTrailing == EmptyView {
    init(metadata: String, pushesMetadataToBottom: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.init(
            metadata: metadata, pushesMetadataToBottom: pushesMetadataToBottom, content: content,
            metadataTrailing: { EmptyView() })
    }
}

struct LibraryHistoryRowLayout<Body: View, Actions: View, Accessory: View, Progress: View>: View {
    @ViewBuilder let bodyContent: () -> Body
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let progress: () -> Progress

    var body: some View {
        LibraryRow {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    bodyContent()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actions()
                }
                .frame(minHeight: 58, alignment: .top)
                .overlay(alignment: .bottomTrailing) {
                    accessory()
                }
                progress()
            }
        }
    }
}

struct LibraryHistoryCardLayout<Body: View, Actions: View, Accessory: View, Progress: View>: View {
    @ViewBuilder let bodyContent: () -> Body
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let progress: () -> Progress

    var body: some View {
        LibraryCard {
            VStack(alignment: .leading, spacing: 8) {
                bodyContent()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 6) {
                    accessory()
                    Spacer(minLength: 4)
                    actions()
                }
                .frame(minHeight: 28)
                progress()
            }
        }
    }
}

struct RadioDot: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOn: Bool
    let onHelp: String
    let offHelp: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if hovering {
                    Circle()
                        .fill(.fill(.controlHover))
                        .frame(width: 28, height: 28)
                }
                if isOn {
                    Circle()
                        .fill(.fill(.accentFill))
                        .frame(width: 17, height: 17)
                    Circle()
                        .fill(.ink(.onAccent))
                        .frame(width: 6, height: 6)
                } else {
                    Circle()
                        .strokeBorder(.ink(.label), lineWidth: 1.5)
                        .frame(width: 17, height: 17)
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isOn)
        .help(isOn ? onHelp : offHelp)
        .accessibilityLabel(isOn ? onHelp : offHelp)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct LibraryCardFooter: View {
    let date: Date?
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if let date {
                Text(date.formatted(.dateTime.month().day().year()))
                    .textRole(.caption)
                    .foregroundStyle(.ink(.faint))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            IconButton(systemName: "pencil", accessibilityLabel: "Edit", size: 28, iconSize: 12, action: onEdit)
                .help("Edit")
            IconButton(
                systemName: "trash",
                accessibilityLabel: "Delete",
                size: 28,
                iconSize: 12,
                hoverTint: .danger,
                action: onDelete
            )
            .help("Delete")
        }
        .frame(minHeight: 28)
    }
}

struct LibraryViewModeSwitcher: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var mode: LibraryViewMode

    var body: some View {
        let outerRadius: CGFloat = theme.id == .folio ? 15 : 11
        let shape = RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
        HStack(spacing: 2) {
            ForEach(LibraryViewMode.allCases) { option in
                LibraryViewModeButton(option: option, isSelected: option == mode) {
                    withAnimation(theme.motion.animation(.toggle, reduceMotion: reduceMotion)) {
                        mode = option
                    }
                }
            }
        }
        .padding(3)
        .background {
            switch theme.id {
            case .folio:
                shape
                    .fill(.fill(.well))
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    theme.color(.bottomEdge, for: colorScheme),
                                    theme.color(.topHighlight, for: colorScheme),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    }
            case .prism:
                shape
                    .fill(.fill(.control))
                    .overlay { shape.strokeBorder(.fill(.divider), lineWidth: 1) }
            }
        }
    }
}

private struct LibraryViewModeButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let option: LibraryViewMode
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    private var label: String { option == .list ? "List view" : "Grid view" }

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 12 : 8
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Button(action: action) {
            Image(systemName: option.icon)
                .iconRole(.control)
                .foregroundStyle(foreground)
                .frame(width: 30, height: theme.metrics.controlHeight - 6)
                .background { itemBackground(shape: shape) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isSelected)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("view-mode-\(option.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var foreground: Color {
        if isSelected { return theme.color(.onAccent, for: colorScheme) }
        return switch theme.id {
        case .folio: theme.color(.accent, for: colorScheme)
        case .prism: theme.color(.label, for: colorScheme)
        }
    }

    @ViewBuilder
    private func itemBackground(shape: RoundedRectangle) -> some View {
        if isSelected {
            switch theme.id {
            case .folio:
                shape
                    .fill(.fill(.selected))
                    .shadow(color: theme.color(.shadow, for: colorScheme).opacity(0.7), radius: 3, x: 0, y: 1.5)
            case .prism:
                shape
                    .fill(.fill(.accentFill))
                    .overlay { shape.strokeBorder(.fill(.topHighlight), lineWidth: 1) }
            }
        } else if hovering {
            shape.fill(theme.id == .folio ? .fill(.sidebarHover) : .fill(.controlHover))
        } else {
            Color.clear
        }
    }
}

struct LibraryEmptyState: View {
    let icon: String
    let title: String
    let description: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .iconRole(.emptyState)
                .foregroundStyle(.ink(.faint))
                .accessibilityHidden(true)
            Text(title)
                .textRole(.sectionTitle)
                .foregroundStyle(.ink(.heading))
            if let description, !description.isEmpty {
                Text(description)
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct LibraryPane<Item: Identifiable, Row: View, Card: View, ListHeader: View, Notice: View, Trailing: View>: View {
    @Environment(\.theme) private var theme
    let items: [Item]
    let isStoreEmpty: Bool
    @Binding var searchText: String
    @Binding var viewMode: LibraryViewMode
    let emptyIcon: String
    let emptyTitle: String
    let emptyDescription: String
    let sectionLabel: String
    @ViewBuilder let toolbarTrailing: () -> Trailing
    @ViewBuilder let listHeader: () -> ListHeader
    @ViewBuilder let notice: () -> Notice
    @ViewBuilder let row: (Item) -> Row
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.contentGap + 3) {
            toolbar
            notice()
            listContent
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            EntryField(
                placeholder: "Search",
                text: $searchText,
                leadingIcon: "magnifyingglass",
                width: 200,
                clearable: true
            )
            Spacer(minLength: 8)
            LibraryViewModeSwitcher(mode: $viewMode)
            toolbarTrailing()
        }
    }

    @ViewBuilder private var listContent: some View {
        if isStoreEmpty {
            LibraryEmptyState(icon: emptyIcon, title: emptyTitle, description: emptyDescription)
                .containerRelativeFrame(.vertical) { length, _ in max(length - 120, 220) }
        } else if items.isEmpty {
            LibraryEmptyState(
                icon: "magnifyingglass",
                title: "No Results",
                description: "No matches for “\(searchText)”."
            )
            .padding(.vertical, 48)
        } else {
            VStack(alignment: .leading, spacing: theme.metrics.contentGap) {
                listHeader()
                Text(sectionLabel.uppercased())
                    .textRole(.caption)
                    .foregroundStyle(.ink(.faint))
                    .padding(.leading, 4)
                switch viewMode {
                case .list:
                    LazyVStack(spacing: theme.id == .folio ? 10 : 8) {
                        ForEach(items) { row($0) }
                    }
                case .grid:
                    LazyVGrid(columns: libraryGridColumns(), spacing: 12) {
                        ForEach(items) { card($0) }
                    }
                }
            }
        }
    }
}

struct EditorHeader: View {
    @Environment(\.theme) private var theme
    let title: String

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .textRole(.sectionTitle)
                .foregroundStyle(.ink(.heading))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, theme.id == .folio ? 14 : 12)
            RowDivider()
        }
        .background {
            ZStack {
                Rectangle().fill(.fill(.sheet))
                if theme.id == .folio { PaperGrainOverlay(opacity: 0.78) }
            }
        }
    }
}

struct EditorFooter: View {
    @Environment(\.theme) private var theme
    let canSave: Bool
    var saveTitle = "Save"
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            RowDivider()
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                ActionButton("Cancel", role: .standard, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                ActionButton(saveTitle, role: .primary, action: onSave)
                    .disabled(!canSave)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background {
            ZStack {
                Rectangle().fill(.fill(.sheet))
                if theme.id == .folio { PaperGrainOverlay(opacity: 0.78) }
            }
        }
    }
}

func mmss(_ t: TimeInterval) -> String {
    let s = max(0, Int(t.rounded()))
    return String(format: "%d:%02d", s / 60, s % 60)
}

private final class ControlAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct ControlAnchorRepresentable: NSViewRepresentable {
    let id: String

    func makeNSView(context: Context) -> ControlAnchorNSView {
        let view = ControlAnchorNSView()
        view.identifier = NSUserInterfaceItemIdentifier(id)
        return view
    }

    func updateNSView(_ nsView: ControlAnchorNSView, context: Context) {
        if nsView.identifier?.rawValue != id {
            nsView.identifier = NSUserInterfaceItemIdentifier(id)
        }
    }
}

extension View {
    @ViewBuilder
    func libraryControlID(_ id: String) -> some View {
        #if DEBUG
            if ControlProbePolicy.isEnabled {
                accessibilityIdentifier(id)
                    .background { ControlAnchorRepresentable(id: id).allowsHitTesting(false) }
            } else {
                accessibilityIdentifier(id)
            }
        #else
            accessibilityIdentifier(id)
        #endif
    }
}
