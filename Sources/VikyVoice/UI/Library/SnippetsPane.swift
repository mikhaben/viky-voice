import Foundation
import SwiftUI

struct SnippetsListView: View {
    @Bindable var store: Store
    @State private var editingSnippet: Snippet?
    @State private var isPresentingNew = false
    @State private var showDeletedWhileEditingAlert = false
    @State private var searchText = ""
    @AppStorage(SettingsKeys.snippetsViewMode) private var viewMode = SettingsDefaults.snippetsViewMode

    /// Empty query = the full list; otherwise a trigger/expansion match, case- and
    /// diacritic-insensitive (`localizedStandardContains`).
    private var filteredSnippets: [Snippet] {
        guard !searchText.isEmpty else { return store.snippets }
        return store.snippets.filter { snippet in
            snippet.triggers.contains { $0.localizedStandardContains(searchText) }
                || snippet.expansion.localizedStandardContains(searchText)
        }
    }

    /// Shown as the persistent hint above a non-empty list and as the empty-state description.
    private static let helperCopy =
        "Say a trigger phrase to insert its snippet. Matching is exact — add a trigger variant for each language you dictate in."

    var body: some View {
        LibraryPane(
            items: filteredSnippets,
            isStoreEmpty: store.snippets.isEmpty,
            searchText: $searchText,
            viewMode: $viewMode,
            emptyIcon: "text.insert",
            emptyTitle: "No Snippets",
            emptyDescription: Self.helperCopy,
            sectionLabel: "Snippets",
            toolbarTrailing: {
                GlassButton("Add Snippet") { isPresentingNew = true }
            },
            listHeader: {
                Footnote(Self.helperCopy)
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
        }
        .sheet(isPresented: $isPresentingNew) {
            SnippetEditorView(title: "New Snippet", snippet: Snippet(triggers: [], expansion: "")) { created in
                let conflicts = Store.snippetTriggerConflicts(created.triggers, in: store.snippets)
                guard conflicts.isEmpty else { return conflicts }
                store.addSnippet(created)
                return []
            }
        }
        .alert("Snippet Deleted", isPresented: $showDeletedWhileEditingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This snippet was deleted while you were editing it.")
        }
    }
}

/// One glass list row for a snippet: the trigger phrases as one plain comma-separated line, the
/// expansion as a quiet monospaced line beneath, and edit/delete with the enable dot (the
/// Transformations radio's look, multi-on semantics) at the far trailing edge — no chips. A
/// disabled row dims its content stack only; the controls stay fully interactive-looking.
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
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.csTitle)
                        .lineLimit(2)
                    Text(snippet.expansion)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.csLabel)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(snippet.isEnabled ? 1 : 0.45)
                HStack(spacing: 2) {
                    GhostIconButton(systemName: "pencil", action: onEdit).help("Edit")
                    GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete).help("Delete")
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
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.csTitle)
                        .lineLimit(2)
                        .opacity(snippet.isEnabled ? 1 : 0.45)
                    Spacer(minLength: 0)
                    RadioDot(isOn: snippet.isEnabled, onHelp: "Disable", offHelp: "Enable", action: onToggle)
                }
                Text(snippet.expansion)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.csLabel)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(snippet.isEnabled ? 1 : 0.45)
                Spacer(minLength: 0)
                LibraryCardFooter(date: snippet.dateAdded, onEdit: onEdit, onDelete: onDelete)
            }
        }
    }
}

private struct SnippetEditorView: View {
    let title: String
    let originalID: UUID
    let originalDate: Date
    /// Persists the edit and returns any conflicting triggers; an empty result means the save
    /// landed and the sheet should close, a non-empty one leaves the sheet open to show the error.
    let onSave: (Snippet) -> [String]
    @Environment(\.dismiss) private var dismiss

    @State private var triggersText: String
    @State private var expansion: String
    @State private var isEnabled: Bool
    @State private var conflictError: String?

    init(title: String, snippet: Snippet, onSave: @escaping (Snippet) -> [String]) {
        self.title = title
        originalID = snippet.id
        originalDate = snippet.dateAdded
        self.onSave = onSave
        _triggersText = State(initialValue: snippet.triggers.joined(separator: ", "))
        _expansion = State(initialValue: snippet.expansion)
        _isEnabled = State(initialValue: snippet.isEnabled)
    }

    /// Comma- or newline-separated variants → trimmed, non-empty trigger tokens — the same parse
    /// the save uses.
    private var parsedTriggers: [String] {
        triggersText.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var canSave: Bool {
        !parsedTriggers.isEmpty && !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        // No ScrollView: the editors have fixed heights, so everything fits — the sheet hugs its
        // content instead of scrolling it.
        VStack(spacing: 0) {
            EditorHeader(title: title)
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    EyebrowCaption(text: "TRIGGERS")
                    PlainTextEditor(text: $triggersText)
                        .padding(8)
                        .frame(height: 64)
                        .cardBackground()
                    Text(
                        "Comma- or newline-separate variants — say any of them to insert this snippet, e.g. my email address."
                    )
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .onChange(of: triggersText) { conflictError = nil }

                if let conflictError {
                    Text(conflictError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.csRed)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    EyebrowCaption(text: "EXPANSION")
                    PlainTextEditor(text: $expansion)
                        .padding(8)
                        .frame(height: 110)
                        .cardBackground()
                    // `verbatim:` — the literal initializer parses Markdown and autolinks the example
                    // address into a live mailto: link.
                    Text(
                        verbatim: "The exact text inserted at the cursor when you say a trigger — e.g. you@example.com."
                    )
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
                    .fixedSize(horizontal: false, vertical: true)
                }

                SettingsGroup("Snippet") {
                    SettingsRow("Enabled") { SettingsToggle(isOn: $isEnabled) }
                }
            }
            .padding(20)
            EditorFooter(canSave: canSave, onCancel: { dismiss() }, onSave: { save() })
        }
        .frame(width: 460)
        .sheetChrome()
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
