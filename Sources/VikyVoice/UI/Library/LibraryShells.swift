import Foundation
import SwiftUI

// MARK: - Library card grid

// Two equal columns with a 10pt gutter, shared by all three Library grids.
private func libraryGridColumns() -> [GridItem] {
    [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
}

/// The shared glass card shell for the Library grids: `csCard` fill + border, an optional violet
/// active ring + soft halo (the app's one-glow rule, reusing `GlowButton`'s violet), and whole-card
/// double-click to edit. Footer actions render unconditionally — hover-gating them broke the copy
/// chooser (opening its menu left the card's hover area, closing the menu mid-flight).
struct LibraryCard<Content: View>: View {
    var isActive = false
    var onDoubleClick: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let body = content()
            // maxHeight fills the grid row's height (set by the row's tallest card) so side-by-side
            // cards match; each card pins its footer down with a Spacer.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12)
            .background { shape.fill(Color.csCard) }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(isActive ? Color.csVoice.opacity(0.55) : Color.csBorder, lineWidth: 1)
            }
            .shadow(color: isActive ? Color.csVoice.opacity(0.2) : .clear, radius: 9)
            .contentShape(Rectangle())
        if let onDoubleClick {
            body.glassHoverHighlight(cornerRadius: 10).onTapGesture(count: 2, perform: onDoubleClick)
        } else {
            body
        }
    }
}

/// The shared glass row shell for the Library lists: a `csCard` fill + border item with the same
/// optional violet active ring + soft halo as `LibraryCard` (the one-glow rule) — the row-mode
/// counterpart. Rows stack with 8pt gaps (set by each list's own `VStack`).
struct LibraryRow<Content: View>: View {
    var isActive = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content()
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { shape.fill(Color.csCard) }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(isActive ? Color.csVoice.opacity(0.55) : Color.csBorder, lineWidth: 1)
            }
            .shadow(color: isActive ? Color.csVoice.opacity(0.2) : .clear, radius: 9)
    }
}

/// Shared history typography and action geometry for Recordings and Meetings. The content closure
/// supplies only the semantic primary/secondary text; this component owns the metadata placement.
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
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(Color.csFaint)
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

/// Shared inner layout for list-mode history items. The bottom accessory and progress line are
/// optional slots: Recordings supplies playback, Meetings supplies only DurationChip.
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

/// Shared inner layout for grid-mode history items, with the same semantic slots as the row.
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

/// The activate/enable dot leading a Transformations row and card and trailing a Snippets row and
/// card: filled violet with a soft glow while on (tap turns it off), a hollow gray ring while off
/// (tap turns it on). Radio-vs-independent-toggle semantics — one active at a time vs any number on
/// — live at the call sites; the dot itself is identical. `onHelp`/`offHelp` supply the two
/// tooltips ("Deactivate"/"Set active" for the radio, "Disable"/"Enable" for the toggle).
struct RadioDot: View {
    let isOn: Bool
    let onHelp: String
    let offHelp: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOn ? Color.csVoice : Color.csLabel)
                .shadow(color: isOn ? Color.csVoice.opacity(0.6) : .clear, radius: isOn ? 4 : 0)
                .frame(width: 22, height: 22)
                .glassHoverHighlight(cornerRadius: 7)
        }
        .buttonStyle(.plain)
        .help(isOn ? onHelp : offHelp)
    }
}

/// The dated edit/delete footer shared by the Transformations and Snippets cards: the added date
/// at the leading edge (omitted when `date` is nil), then pencil/trash pinned trailing. Double-
/// click-to-edit is wired by the enclosing `LibraryCard`.
struct LibraryCardFooter: View {
    let date: Date?
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if let date {
                Text(date.formatted(.dateTime.month().day().year()))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            GhostIconButton(systemName: "pencil", action: onEdit)
            GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete)
        }
        .frame(minHeight: 24)
    }
}

// MARK: - Library pane scaffold

/// The shared scaffold for the three Library panes (Recordings / Transformations / Snippets): the
/// search-field + view-mode toolbar, the empty-store and no-search-results placeholders, and the
/// list/grid dispatch over `items`. Each pane's own view keeps whatever diverges — Recordings'
/// debounced async search, the editors' sheets and lifecycle hooks — and supplies its already-
/// filtered `items`, its store-empty flag, its empty-state copy, its distinct trailing toolbar
/// buttons, an optional list header (Snippets' helper caption), and the row/card builders. Row and
/// Card stay generic (no `AnyView`) so `ForEach` identity is preserved.
struct LibraryPane<Item: Identifiable, Row: View, Card: View, ListHeader: View, Trailing: View>: View {
    let items: [Item]
    /// Whether the *full* store (not the filtered `items`) is empty — decides the empty-store
    /// placeholder vs the no-search-results one.
    let isStoreEmpty: Bool
    @Binding var searchText: String
    @Binding var viewMode: LibraryViewMode
    /// The store-empty placeholder's SF Symbol, title, and description.
    let emptyIcon: String
    let emptyTitle: String
    let emptyDescription: String
    /// The uppercase section label above a non-empty list ("Recordings" / "Presets" / "Snippets").
    let sectionLabel: String
    @ViewBuilder let toolbarTrailing: () -> Trailing
    /// Rendered above the section label — Snippets' helper caption; `EmptyView` for the others.
    @ViewBuilder let listHeader: () -> ListHeader
    @ViewBuilder let row: (Item) -> Row
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            listContent
        }
    }

    private var toolbar: some View {
        HStack {
            GlassTextField(placeholder: "Search", text: $searchText, leadingIcon: "magnifyingglass", width: 180)
            Spacer()
            ViewModeSwitcher(mode: $viewMode)
            toolbarTrailing()
        }
    }

    @ViewBuilder private var listContent: some View {
        if isStoreEmpty {
            ContentUnavailableView(emptyTitle, systemImage: emptyIcon, description: Text(emptyDescription))
                .frame(maxWidth: .infinity)
                // Fill the scroll viewport so the placeholder centers instead of hugging the top.
                .containerRelativeFrame(.vertical) { length, _ in max(length - 100, 200) }
        } else if items.isEmpty {
            ContentUnavailableView.search(text: searchText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                listHeader()
                EyebrowCaption(text: sectionLabel)
                switch viewMode {
                case .list:
                    // Lazy like the grid branch: rows are heavy glass cards and history is
                    // unbounded, so materializing every row up front makes pane-open cost grow
                    // linearly with the archive.
                    LazyVStack(spacing: 8) {
                        ForEach(items) { row($0) }
                    }
                case .grid:
                    LazyVGrid(columns: libraryGridColumns(), spacing: 10) {
                        ForEach(items) { card($0) }
                    }
                }
            }
        }
    }
}

// MARK: - Editor chrome

/// The slim strip naming an editor sheet — `EditorFooter`'s top counterpart. Carries its own
/// solid fill so scroll content rubber-banding under the pinned inset never shows through.
struct EditorHeader: View {
    let title: String
    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.csTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(height: 38)
            GlassDivider()
        }
        .background(Color.csSheet)
    }
}

/// The shared footer for both editor sheets, so the two read identically: a divider, then a
/// trailing Cancel (`GlassButton`) and the violet `GlowButton` primary action. `GlowButton` carries
/// no disabled state of its own, so Save is dimmed, desaturated, and made non-interactive (pointer
/// AND ⏎) while `canSave` is false; Cancel keeps Esc via `.cancelAction`, Save keeps ⏎ via
/// `.defaultAction`, replacing the keyboard equivalents the removed toolbar provided.
struct EditorFooter: View {
    let canSave: Bool
    /// The primary action's title, for a create flow whose commit isn't a save.
    var saveTitle = "Save"
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            GlassDivider()
            HStack(spacing: 8) {
                Spacer()
                GlassButton("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                GlowButton(saveTitle, action: onSave)
                    .disabled(!canSave)
                    .opacity(canSave ? 1 : 0.4)
                    .saturation(canSave ? 1 : 0.4)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        // Solid, like `EditorHeader`: pinned as a bottom inset over a scrolling body, content
        // must never show through it.
        .background(Color.csSheet)
    }
}

// MARK: - Duration helper

// m:ss for durations and playback readouts.
func mmss(_ t: TimeInterval) -> String {
    let s = max(0, Int(t.rounded()))
    return String(format: "%d:%02d", s / 60, s % 60)
}
