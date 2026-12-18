/// The app-wide window navigation key: the Library and Settings panes plus the account-card
/// `about` pane. Lives at top level (not nested in `MainWindowView`) because non-UI code routes to
/// it too — `WindowManager` deep-links to a pane, `SettingsPaneRoute` maps a thrown error to the
/// pane that fixes it. Raw values are persisted/routed, so they must stay stable.
enum Pane: String, Identifiable, Hashable, CaseIterable {
    case recordings, meetings, transformations, snippets
    case general, recording, meetingSettings, transcription, personalization, voice, apiKeys, shortcuts, mcp
    // Reached from the sidebar's account card, not the Library/Settings lists.
    case about

    static let library: [Pane] = [.recordings, .meetings, .transformations, .snippets]
    static let settings: [Pane] = [
        .general, .recording, .meetingSettings, .transcription, .personalization, .voice, .apiKeys, .shortcuts, .mcp,
    ]

    var id: Self { self }

    var title: String {
        switch self {
        case .recordings: "Recordings"
        case .meetings: "Meetings"
        case .transformations: "Transformations"
        case .snippets: "Snippets"
        case .general: "General"
        case .recording: "Recording"
        case .meetingSettings: "Meetings"
        case .transcription: "Transcription"
        case .personalization: "Personalization"
        case .voice: "Voice"
        case .apiKeys: "API Keys"
        case .mcp: "MCP Server"
        case .shortcuts: "Shortcuts"
        case .about: "About & License"
        }
    }

    var icon: String {
        switch self {
        case .recordings: "waveform"
        case .meetings: "person.2.wave.2"
        case .transformations: "wand.and.stars"
        case .snippets: "text.insert"
        case .general: "gearshape"
        case .recording: "mic"
        case .meetingSettings: "person.2.wave.2.fill"
        case .transcription: "text.bubble"
        case .personalization: "person.text.rectangle"
        case .voice: "person.wave.2"
        case .apiKeys: "key"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        }
    }
}
