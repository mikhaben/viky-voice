import SwiftUI

struct MeetingStartButton: View {
    let coordinator: MeetingCoordinator?

    private var canStart: Bool { coordinator?.canRequestRecording == true }

    var body: some View {
        GlowButton("Start Meeting", systemImage: "record.circle") {
            coordinator?.requestRecording()
        }
        .fixedSize()
        .disabled(!canStart)
        .opacity(canStart ? 1 : 0.45)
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
        VStack(alignment: .leading, spacing: 14) {
            Text(MeetingStartNotice.title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.csTitle)
            if changed {
                Text("Your settings changed. Check this again before starting.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.meetingDanger)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(notice?.paragraphs ?? [], id: \.self) { Text($0) }
            }
            .font(.system(size: 13))
            .lineSpacing(3)
            .foregroundStyle(Color.csTitle.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
            Text(MeetingStartNotice.consent)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.csTitle)
            HStack(spacing: 8) {
                Spacer()
                GlassButton("Cancel") { coordinator.cancelStart() }
                    .keyboardShortcut(.cancelAction)
                GlowButton("Start Meeting") { coordinator.confirmStart() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 440, alignment: .leading)
        .sheetChrome()
        .onChange(of: coordinator.pendingStart) { _, pending in
            guard let updated = pending?.notice, updated != notice else { return }
            notice = updated
            changed = true
        }
    }
}
