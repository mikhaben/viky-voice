import SwiftUI
import VikyEngineCore

enum RememberedSpeakers {
    static func voices(_ speakers: [StoredSpeaker]) -> [StoredSpeaker] {
        speakers.filter { !$0.embedding.isEmpty }.sorted { lhs, rhs in
            switch (lhs.name, rhs.name) {
            case (let left?, let right?): left.localizedStandardCompare(right) == .orderedAscending
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.id < rhs.id
            }
        }
    }

    static func appearances(in entries: [MeetingEntry]) -> [String: [MeetingEntry]] {
        var appearances: [String: [MeetingEntry]] = [:]
        for entry in entries {
            let ids = Set(
                entry.segments.compactMap { segment -> String? in
                    guard segment.source == .system, let id = segment.speakerID, id != MeetingSpeakerProfile.selfID
                    else { return nil }
                    return id
                })
            for id in ids { appearances[id, default: []].append(entry) }
        }
        return appearances
    }
}

struct RememberedSpeakersRows: View {
    let speakerStore: MeetingSpeakerStore
    let meetings: [MeetingEntry]
    let onForgetAll: () -> Void
    @State private var isExpanded: Bool

    init(
        speakerStore: MeetingSpeakerStore, meetings: [MeetingEntry], isExpanded: Bool = false,
        onForgetAll: @escaping () -> Void
    ) {
        self.speakerStore = speakerStore
        self.meetings = meetings
        self.onForgetAll = onForgetAll
        _isExpanded = State(initialValue: isExpanded)
    }

    var body: some View {
        let voices = RememberedSpeakers.voices(speakerStore.speakers)
        if voices.isEmpty {
            SettingsRow("Speaker names", subtitle: "\(speakerStore.speakers.count) saved without a voiceprint") {
                forgetButton
            }
        } else {
            SettingsRow("Remembered speakers") {
                HStack(spacing: 12) {
                    CountDisclosureButton(
                        title: "\(voices.count) voice\(voices.count == 1 ? "" : "s")",
                        subject: "voices", isExpanded: $isExpanded
                    )
                    .accessibilityIdentifier("remembered-speakers-disclosure")
                    forgetButton
                }
            }
            if isExpanded {
                let appearances = RememberedSpeakers.appearances(in: meetings)
                ForEach(voices) { voice in
                    GlassDivider()
                    RememberedSpeakerRow(
                        speaker: voice, meetings: appearances[voice.id] ?? [], speakerStore: speakerStore)
                }
            }
        }
    }

    private var forgetButton: some View {
        GlassButton("Forget all", systemImage: "trash", foreground: .csRed, action: onForgetAll)
    }
}

private struct RememberedSpeakerRow: View {
    let speaker: StoredSpeaker
    let meetings: [MeetingEntry]
    let speakerStore: MeetingSpeakerStore
    @State private var isRenaming = false
    @State private var showsMeetings = false

    var body: some View {
        HStack(spacing: 10) {
            Text(speaker.name ?? "Unnamed voice")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(speaker.name == nil ? Color.csLabel : Color.csTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if meetings.isEmpty {
                Text("No saved meetings")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
            } else {
                meetingsButton
            }
            GhostIconButton(systemName: "pencil") { isRenaming = true }
                .help("Rename")
                .accessibilityLabel("Rename \(speaker.name ?? "unnamed voice")")
                .meetingSpeakerRenamePopover(
                    isPresented: $isRenaming, speakerID: speaker.id, speakerStore: speakerStore)
        }
        .padding(.vertical, 8)
        .padding(.leading, 26)
        .padding(.trailing, 14)
    }

    private var meetingsButton: some View {
        Button {
            showsMeetings.toggle()
        } label: {
            HStack(spacing: 5) {
                Text("\(meetings.count) meeting\(meetings.count == 1 ? "" : "s")")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.csTitle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.csAccent)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .glassHoverHighlight(cornerRadius: 7)
            .chipBackground()
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showsMeetings, arrowEdge: .bottom) {
            let list = VStack(alignment: .leading, spacing: 1) {
                ForEach(meetings) { meeting in
                    meetingRow(meeting)
                }
            }
            .padding(6)

            ViewThatFits(in: .vertical) {
                list
                ScrollView { list }
            }
            .frame(minWidth: 220, maxHeight: 320)
        }
    }

    private func meetingRow(_ meeting: MeetingEntry) -> some View {
        Button {
            showsMeetings = false
            WindowManager.shared.show(meeting: meeting.id)
        } label: {
            HStack(spacing: 10) {
                Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.csTitle)
                Spacer(minLength: 12)
                Text(MeetingUIProjection.duration(meeting.durationSeconds))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.csFaint)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassHoverHighlight(cornerRadius: 6)
        }
        .buttonStyle(.plain)
    }
}
