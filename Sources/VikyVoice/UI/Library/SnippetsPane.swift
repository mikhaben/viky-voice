import AppKit
import Foundation
import SwiftUI

struct SnippetsListView: MainWindowPage {
    static var pane: Pane { .snippets }

    private struct LiveData: Equatable {
        let snippets: [Snippet]
        let settingsLoadFailure: StoreLoadFailure?
        let snippetsRecovery: StoreFileRecovery?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.settingsLoadFailure == rhs.settingsLoadFailure
                && lhs.snippetsRecovery == rhs.snippetsRecovery
                && lhs.snippets.count == rhs.snippets.count
                && zip(lhs.snippets, rhs.snippets).allSatisfy { left, right in
                    left.id == right.id
                        && left.triggers == right.triggers
                        && left.expansion == right.expansion
                        && left.isEnabled == right.isEnabled
                        && left.dateAdded == right.dateAdded
                }
        }
    }

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager
    @Bindable var store: Store
    var hooks: MainWindowPageHooks? = nil
    @State private var feedHolder = PageDataFeedHolder<LiveData>()
    @State private var editingSnippet: Snippet?
    @State private var isPresentingNew = false
    @State private var showDeletedWhileEditingAlert = false
    @State private var searchText: String
    @AppStorage(SettingsKeys.snippetsViewMode) private var viewMode = SettingsDefaults.snippetsViewMode

    init(
        store: Store,
        hooks: MainWindowPageHooks? = nil,
        initialSearchText: String = ""
    ) {
        self.store = store
        self.hooks = hooks
        self._searchText = State(initialValue: initialSearchText)
    }

    private var activeWindowManager: WindowManager { injectedWindowManager ?? .shared }

    func handlePageShown() {}

    private func filteredSnippets(from items: [Snippet]) -> [Snippet] {
        guard !searchText.isEmpty else { return items }
        return items.filter { snippet in
            snippet.triggers.contains { $0.localizedStandardContains(searchText) }
                || snippet.expansion.localizedStandardContains(searchText)
        }
    }

    private static let helperCopy =
        "Say a trigger phrase to insert its snippet. Matching is exact — add a trigger variant for each language you dictate in."

    var pageContent: some View {
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .snippets,
            hooks: hooks,
            read: {
                LiveData(
                    snippets: store.snippets,
                    settingsLoadFailure: store.settingsLoadFailure,
                    snippetsRecovery: store.snippetsRecovery
                )
            }
        )
        let live = feed.value
        LibraryPane(
            items: filteredSnippets(from: live.snippets),
            isStoreEmpty: live.snippets.isEmpty,
            searchText: $searchText,
            viewMode: $viewMode,
            emptyIcon: "text.insert",
            emptyTitle: "No Snippets",
            emptyDescription: Self.helperCopy,
            sectionLabel: "Snippets",
            toolbarTrailing: {
                ActionButton("Add Snippet", role: .standard) { isPresentingNew = true }
            },
            listHeader: {
                HelperText(Self.helperCopy)
            },
            notice: {
                storeNotice(failure: live.settingsLoadFailure, recovery: live.snippetsRecovery)
            },
            row: { snippet in
                SnippetRow(
                    snippet: snippet,
                    onToggle: {
                        var updated = snippet
                        updated.isEnabled.toggle()
                        store.updateSnippet(updated)
                    },
                    onEdit: { editingSnippet = snippet },
                    onDelete: { store.deleteSnippet(snippet) })
            },
            card: { snippet in
                SnippetCard(
                    snippet: snippet,
                    onToggle: {
                        var updated = snippet
                        updated.isEnabled.toggle()
                        store.updateSnippet(updated)
                    },
                    onEdit: { editingSnippet = snippet },
                    onDelete: { store.deleteSnippet(snippet) })
            }
        )
        .sheet(item: $editingSnippet) { snippet in
            SnippetEditorView(title: "Edit Snippet", snippet: snippet) { updated in
                let conflicts = Store.snippetTriggerConflicts(
                    updated.triggers, in: store.snippets, excluding: updated.id)
                guard conflicts.isEmpty else { return conflicts }
                if !store.updateSnippet(updated) { showDeletedWhileEditingAlert = true }
                return []
            }
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
        }
        .sheet(isPresented: $isPresentingNew) {
            SnippetEditorView(title: "New Snippet", snippet: Snippet(triggers: [], expansion: "")) { created in
                let conflicts = Store.snippetTriggerConflicts(created.triggers, in: store.snippets)
                guard conflicts.isEmpty else { return conflicts }
                store.addSnippet(created)
                return []
            }
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
        }
        .alert("Snippet Deleted", isPresented: $showDeletedWhileEditingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This snippet was deleted while you were editing it.")
        }
        .onChange(of: searchText) { _, newValue in
            activeWindowManager.setSavedSearchText(newValue, for: .snippets)
        }
        .onPageHidden {
            if !searchText.isEmpty { searchText = "" }
            if editingSnippet != nil { editingSnippet = nil }
            if isPresentingNew { isPresentingNew = false }
            if showDeletedWhileEditingAlert { showDeletedWhileEditingAlert = false }
        }
        .onDisappear { feedHolder.stop() }
    }

    @ViewBuilder
    private func storeNotice(failure: StoreLoadFailure?, recovery: StoreFileRecovery?) -> some View {
        if let failure {
            InlineStatus(
                .error,
                "\(failure.localizedDescription). Changes won’t be saved until it is resolved.",
                actionTitle: "Show in Finder"
            ) {
                NSWorkspace.shared.open(Store.appSupportDirectory)
            }
        } else if let recovery {
            HStack(spacing: 8) {
                InlineStatus(
                    .warning,
                    "Saved snippets were \(recovery.reason) and backed up to \(recovery.backupName).",
                    actionTitle: "Show in Finder"
                ) {
                    NSWorkspace.shared.open(Store.appSupportDirectory)
                }
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Dismiss notice",
                    size: 28,
                    iconSize: 11
                ) {
                    store.dismissSnippetsRecovery()
                }
                .help("Dismiss")
                .libraryControlID("dismiss-snippets-recovery")
            }
        }
    }
}

private struct SnippetRow: View {
    let snippet: Snippet
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        LibraryRow {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(snippet.triggers.joined(separator: ", "))
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                        .lineLimit(2)
                    Text(snippet.expansion)
                        .textRole(.mono)
                        .foregroundStyle(.ink(.label))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(snippet.isEnabled ? 1 : 0.45)
                HStack(spacing: 2) {
                    IconButton(
                        systemName: "pencil", accessibilityLabel: "Edit snippet", size: 28, iconSize: 12, action: onEdit
                    )
                    .help("Edit")
                    IconButton(
                        systemName: "trash",
                        accessibilityLabel: "Delete snippet",
                        size: 28,
                        iconSize: 12,
                        hoverTint: .danger,
                        action: onDelete
                    )
                    .help("Delete")
                    RadioDot(isOn: snippet.isEnabled, onHelp: "Disable", offHelp: "Enable", action: onToggle)
                }
            }
        }
    }
}

private struct SnippetCard: View {
    let snippet: Snippet
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        LibraryCard(onDoubleClick: onEdit) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Text(snippet.triggers.joined(separator: ", "))
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                        .lineLimit(2)
                        .opacity(snippet.isEnabled ? 1 : 0.45)
                    Spacer(minLength: 0)
                    RadioDot(isOn: snippet.isEnabled, onHelp: "Disable", offHelp: "Enable", action: onToggle)
                }
                Text(snippet.expansion)
                    .textRole(.mono)
                    .foregroundStyle(.ink(.label))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(snippet.isEnabled ? 1 : 0.45)
                Spacer(minLength: 0)
                LibraryCardFooter(date: snippet.dateAdded, onEdit: onEdit, onDelete: onDelete)
            }
        }
    }
}

struct SnippetEditorView: View {
    @Environment(\.theme) private var theme
    let title: String
    let originalID: UUID
    let originalDate: Date
    let onSave: (Snippet) -> [String]
    @Environment(\.dismiss) private var dismiss

    @State private var triggersText: String
    @State private var expansion: String
    @State private var isEnabled: Bool
    @State private var conflictError: String?

    init(title: String, snippet: Snippet, conflictError: String? = nil, onSave: @escaping (Snippet) -> [String]) {
        self.title = title
        originalID = snippet.id
        originalDate = snippet.dateAdded
        self.onSave = onSave
        _triggersText = State(initialValue: snippet.triggers.joined(separator: ", "))
        _expansion = State(initialValue: snippet.expansion)
        _isEnabled = State(initialValue: snippet.isEnabled)
        _conflictError = State(initialValue: conflictError)
    }

    private var parsedTriggers: [String] {
        triggersText.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var canSave: Bool {
        !parsedTriggers.isEmpty && !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.sheetRadius, style: .continuous)
        VStack(spacing: 0) {
            EditorHeader(title: title)
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("TRIGGERS")
                        .textRole(.caption)
                        .foregroundStyle(.ink(.faint))
                    PlainTextEditor(text: $triggersText)
                        .padding(8)
                        .frame(height: 64)
                        .background { Surface(kind: .well, cornerRadius: theme.metrics.fieldRadius) }
                        .clipShape(RoundedRectangle(cornerRadius: theme.metrics.fieldRadius, style: .continuous))
                    HelperText(
                        "Comma- or newline-separate variants — say any of them to insert this snippet, e.g. my email address."
                    )
                }
                .onChange(of: triggersText) { conflictError = nil }

                if let conflictError {
                    InlineStatus(.error, conflictError)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("EXPANSION")
                        .textRole(.caption)
                        .foregroundStyle(.ink(.faint))
                    PlainTextEditor(text: $expansion)
                        .padding(8)
                        .frame(height: 110)
                        .background { Surface(kind: .well, cornerRadius: theme.metrics.fieldRadius) }
                        .clipShape(RoundedRectangle(cornerRadius: theme.metrics.fieldRadius, style: .continuous))
                    Text(
                        verbatim: "The exact text inserted at the cursor when you say a trigger — e.g. you@example.com."
                    )
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
                    .fixedSize(horizontal: false, vertical: true)
                }

                SettingsCard {
                    SettingRow("Enabled") {
                        ThemeToggle(isOn: $isEnabled, label: "Enabled")
                    }
                }
            }
            .padding(20)
            EditorFooter(canSave: canSave, onCancel: { dismiss() }, onSave: { save() })
        }
        .frame(width: 460)
        .background { Surface(kind: .sheet) }
        .clipShape(shape)
        .presentationBackground(.clear)
    }

    private func save() {
        let snippet = Snippet(
            id: originalID, triggers: parsedTriggers, expansion: expansion,
            isEnabled: isEnabled, dateAdded: originalDate)
        let conflicts = onSave(snippet)
        if conflicts.isEmpty {
            dismiss()
        } else {
            conflictError = "Already used by another snippet: \(conflicts.joined(separator: ", "))"
        }
    }
}
