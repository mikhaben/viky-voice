enum Pane: String, Identifiable, Hashable, CaseIterable {
    case recordings, meetings, transformations, snippets
    case general, appearance, recording, meetingSettings, transcription, personalization, voice, apiKeys, shortcuts, mcp
    case about

    static let library: [Pane] = [.recordings, .meetings, .transformations, .snippets]
    static let settings: [Pane] = [
        .general, .appearance, .recording, .meetingSettings, .transcription, .personalization, .voice, .apiKeys,
        .shortcuts, .mcp,
    ]

    var id: Self { self }

    var title: String {
        switch self {
        case .recordings: "Recordings"
        case .meetings: "Meetings"
        case .transformations: "Transformations"
        case .snippets: "Snippets"
        case .general: "General"
        case .appearance: "Appearance"
        case .recording: "Recording"
        case .meetingSettings: "Meetings"
        case .transcription: "Transcription"
        case .personalization: "Personalization"
        case .voice: "Voice"
        case .apiKeys: "API Keys"
        case .mcp: "MCP Server"
        case .shortcuts: "Shortcuts"
        case .about: "Viky Voice"
        }
    }

    var icon: String {
        switch self {
        case .recordings: "waveform"
        case .meetings: "person.2"
        case .transformations: "wand.and.stars"
        case .snippets: "text.insert"
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .recording: "mic"
        case .meetingSettings: "person.2"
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
