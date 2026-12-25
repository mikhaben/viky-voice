import SwiftUI

struct MeetingSpeakerRenameButton<Label: View>: View {
    let speakerID: String
    let speakerStore: MeetingSpeakerStore
    let onWillRename: (() -> Void)?
    let label: Label
    @State private var isRenaming = false

    init(
        speakerID: String, speakerStore: MeetingSpeakerStore, onWillRename: (() -> Void)? = nil,
        @ViewBuilder label: () -> Label
    ) {
        self.speakerID = speakerID
        self.speakerStore = speakerStore
        self.onWillRename = onWillRename
        self.label = label()
    }

    var body: some View {
        Button {
            onWillRename?()
            isRenaming = true
        } label: {
            label
        }
        .buttonStyle(.plain)
        .meetingSpeakerRenamePopover(isPresented: $isRenaming, speakerID: speakerID, speakerStore: speakerStore)
    }
}

extension View {
    func meetingSpeakerRenamePopover(
        isPresented: Binding<Bool>, speakerID: String, speakerStore: MeetingSpeakerStore
    ) -> some View {
        modifier(
            MeetingSpeakerRenamePopover(isPresented: isPresented, speakerID: speakerID, speakerStore: speakerStore))
    }
}

enum MeetingSpeakerRename {
    @MainActor
    static func save(_ draft: String, id: String, in store: MeetingSpeakerStore) async -> String? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (store.name(for: id) ?? "") else { return nil }
        do {
            try await store.rename(id: id, to: draft)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

private struct MeetingSpeakerRenamePopover: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isPresented: Bool
    let speakerID: String
    let speakerStore: MeetingSpeakerStore
    @State private var draftName = ""
    @State private var errorMessage: String?
    @State private var didSave = false
    @State private var dismissalError: String?

    func body(content: Content) -> some View {
        content
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                MeetingSpeakerRenameForm(draftName: $draftName, errorMessage: errorMessage, onSave: save)
                    .environment(\.theme, theme)
                    .environment(\.colorScheme, colorScheme)
                    .presentationBackground(theme.color(.menu, for: colorScheme))
            }
            .onChange(of: isPresented) { _, presented in
                if presented {
                    draftName = speakerStore.name(for: speakerID) ?? ""
                    errorMessage = nil
                    didSave = false
                } else if !didSave {
                    let draft = draftName
                    Task { dismissalError = await MeetingSpeakerRename.save(draft, id: speakerID, in: speakerStore) }
                }
            }
            .onChange(of: draftName) { errorMessage = nil }
            .alert(
                "Couldn’t Rename Speaker",
                isPresented: Binding(
                    get: { dismissalError != nil }, set: { if !$0 { dismissalError = nil } })
            ) {
                Button("OK", role: .cancel) { dismissalError = nil }
            } message: {
                Text(dismissalError ?? "")
            }
    }

    private func save() {
        let draft = draftName
        Task {
            if let message = await MeetingSpeakerRename.save(draft, id: speakerID, in: speakerStore) {
                errorMessage = message
            } else {
                didSave = true
                isPresented = false
            }
        }
    }
}

struct MeetingSpeakerRenameForm: View {
    @Environment(\.theme) private var theme
    @Binding var draftName: String
    let errorMessage: String?
    let onSave: () -> Void

    private static let fieldWidth: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Speaker name")
                .textRole(.control)
                .foregroundStyle(.ink(.heading))
            EntryField(placeholder: "Name", text: $draftName, width: Self.fieldWidth, onCommit: onSave)
            if let errorMessage {
                InlineStatus(.error, errorMessage)
                    .frame(width: Self.fieldWidth, alignment: .leading)
            }
            HStack {
                Spacer(minLength: 0)
                ActionButton("Done", role: .primary, action: onSave)
            }
        }
        .padding(14)
        .background {
            if theme.id == .folio { PaperGrainOverlay(opacity: 0.72) }
        }
    }
}
