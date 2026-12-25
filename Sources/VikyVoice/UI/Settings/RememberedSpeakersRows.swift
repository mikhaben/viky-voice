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
                }
            )
            for id in ids { appearances[id, default: []].append(entry) }
        }
        return appearances
    }
}

struct RememberedSpeakersRows: View {
    @Environment(\.windowManager) private var injectedWindowManager
    let speakerStore: MeetingSpeakerStore
    let meetings: [MeetingEntry]
    let onForgetAll: () -> Void
    @State private var isExpanded: Bool

    private var activeWindowManager: WindowManager? { injectedWindowManager }

    init(
        speakerStore: MeetingSpeakerStore,
        meetings: [MeetingEntry],
        isExpanded: Bool = false,
        onForgetAll: @escaping () -> Void
    ) {
        self.speakerStore = speakerStore
        self.meetings = meetings
        self.onForgetAll = onForgetAll
        _isExpanded = State(initialValue: isExpanded)
    }

    var body: some View {
        let voices = RememberedSpeakers.voices(speakerStore.speakers)
        Group {
            if voices.isEmpty {
                SettingRow("Speaker names", subtitle: "\(speakerStore.speakers.count) saved without a voiceprint") {
                    forgetButton
                }
            } else {
                SettingRow("Remembered speakers") {
                    HStack(spacing: 12) {
                        DisclosureCountButton(
                            title: "\(voices.count) voice\(voices.count == 1 ? "" : "s")",
                            subject: "voices",
                            isExpanded: $isExpanded
                        )
                        .accessibilityIdentifier("remembered-speakers-disclosure")
                        forgetButton
                    }
                }
                if isExpanded {
                    let appearances = RememberedSpeakers.appearances(in: meetings)
                    ForEach(voices) { voice in
                        RowDivider()
                        RememberedSpeakerRow(
                            speaker: voice,
                            meetings: appearances[voice.id] ?? [],
                            speakerStore: speakerStore
                        )
                    }
                }
            }
        }
        .onPageAppear {
            if !isExpanded, activeWindowManager?.savedRememberedSpeakersExpanded == true {
                isExpanded = true
            }
        }
        .onChange(of: isExpanded) { _, updated in
            activeWindowManager?.savedRememberedSpeakersExpanded = updated
        }
        .onPageHidden {
            if isExpanded { isExpanded = false }
        }
    }

    private var forgetButton: some View {
        ActionButton("Forget all", systemImage: "trash", role: .destructive, action: onForgetAll)
    }
}

private struct RememberedSpeakerRow: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let speaker: StoredSpeaker
    let meetings: [MeetingEntry]
    let speakerStore: MeetingSpeakerStore
    @State private var isRenaming = false
    @State private var showsMeetings = false
    @State private var hoveringMeetings = false

    var body: some View {
        HStack(spacing: 10) {
            Text(speaker.name ?? "Unnamed voice")
                .textRole(.row)
                .foregroundStyle(speaker.name == nil ? .ink(.label) : .ink(.title))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if meetings.isEmpty {
                Text("No saved meetings")
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
            } else {
                meetingsButton
            }
            IconButton(
                systemName: "pencil",
                accessibilityLabel: "Rename \(speaker.name ?? "unnamed voice")",
                hoverTint: .accent
            ) {
                isRenaming = true
            }
            .help("Rename")
            .meetingSpeakerRenamePopover(
                isPresented: $isRenaming,
                speakerID: speaker.id,
                speakerStore: speakerStore
            )
        }
        .padding(.vertical, 10)
        .padding(.leading, 14)
        .onPageHidden {
            if isRenaming { isRenaming = false }
            if showsMeetings { showsMeetings = false }
        }
    }

    private var meetingsButton: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.controlRadius, style: .continuous)
        return Button {
            showsMeetings.toggle()
        } label: {
            HStack(spacing: 6) {
                Text("\(meetings.count) meeting\(meetings.count == 1 ? "" : "s")")
                    .textRole(.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.id == .folio ? .ink(.accent) : .ink(.title))
                Image(systemName: "chevron.down")
                    .iconRole(.micro)
                    .foregroundStyle(.ink(.accent))
                    .rotationEffect(.degrees(showsMeetings ? 180 : 0))
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 30)
            .background(shape.fill(.fill(hoveringMeetings ? .controlHover : .control)))
            .overlay { shape.strokeBorder(.fill(.divider), lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hoveringMeetings = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hoveringMeetings)
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: showsMeetings)
        .popover(isPresented: $showsMeetings, arrowEdge: .bottom) {
            let list = VStack(alignment: .leading, spacing: 2) {
                ForEach(meetings) { meeting in
                    RememberedSpeakerMeetingRow(meeting: meeting) {
                        showsMeetings = false
                        WindowManager.shared.show(meeting: meeting.id)
                    }
                }
            }
            .padding(7)

            ViewThatFits(in: .vertical) {
                list
                ScrollView { list }
            }
            .frame(minWidth: 220, maxHeight: 320)
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
            .presentationBackground(theme.color(.menu, for: colorScheme))
        }
    }
}

private struct RememberedSpeakerMeetingRow: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let meeting: MeetingEntry
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.menuItemRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .textRole(.detail)
                    .foregroundStyle(.ink(.title))
                Spacer(minLength: 12)
                Text(MeetingUIProjection.duration(meeting.durationSeconds))
                    .textRole(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.ink(.faint))
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(hovering ? theme.color(.controlHover, for: colorScheme) : .clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
    }
}
