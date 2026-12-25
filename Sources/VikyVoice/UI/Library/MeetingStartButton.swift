import SwiftUI

struct MeetingStartButton: View {
    let coordinator: MeetingCoordinator?

    private var canStart: Bool { coordinator?.canRequestRecording == true }

    var body: some View {
        ActionButton("Start Meeting", systemImage: "record.circle", role: .primary) {
            coordinator?.requestRecording()
        }
        .fixedSize()
        .disabled(!canStart)
        .accessibilityIdentifier("meeting-start-button")
    }
}

struct MeetingConsentSheet: View {
    let coordinator: MeetingCoordinator
    @State private var notice: MeetingStartNotice?
    @State private var changed = false

    init(coordinator: MeetingCoordinator) {
        self.coordinator = coordinator
        _notice = State(initialValue: coordinator.pendingStart?.notice)
    }

    var body: some View {
        ModalSheet(title: MeetingStartNotice.title, width: 450) {
            VStack(alignment: .leading, spacing: 12) {
                if changed {
                    InlineStatus(.warning, "Your settings changed. Check this again before starting.")
                }
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(notice?.paragraphs ?? [], id: \.self) {
                        Text($0)
                            .textRole(.detail)
                            .lineSpacing(3)
                            .foregroundStyle(.ink(.label))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(MeetingStartNotice.consent)
                    .textRole(.control)
                    .foregroundStyle(.ink(.title))
            }
        } footer: {
            ActionButton("Cancel", role: .standard) { coordinator.cancelStart() }
                .keyboardShortcut(.cancelAction)
            ActionButton("Start Meeting", role: .primary) { coordinator.confirmStart() }
                .keyboardShortcut(.defaultAction)
        }
        .presentationBackground(.clear)
        .onChange(of: coordinator.pendingStart) { _, pending in
            guard let updated = pending?.notice, updated != notice else { return }
            notice = updated
            changed = true
        }
    }
}
