import AppKit
import Observation

@MainActor
@Observable
final class StudioModel {
    let voice: VoiceInput
    var colors = ThemeColors.lilac {
        didSet {
            if colors.theme == .folio { lastFolioColors = colors } else { lastPrismColors = colors }
        }
    }
    var theme: AppTheme {
        get { colors.theme }
        set {
            guard newValue != colors.theme else { return }
            colors = newValue == .folio ? lastFolioColors : lastPrismColors
        }
    }
    var style = WidgetStyle.ember
    var isComparing = false {
        didSet { if isComparing { isActualSize = false } }
    }
    var isActualSize = false {
        didSet { if isActualSize { isComparing = false } }
    }
    var isDark = false
    var isFloating = false
    private(set) var scene = WidgetScene.recording
    private(set) var card: WidgetCard?
    private(set) var replays = 0

    var widgetTheme: WidgetTheme { WidgetTheme.resolved(colors: colors, isDark: isDark) }

    @ObservationIgnored private var lastFolioColors = ThemeColors.lilac
    @ObservationIgnored private var lastPrismColors = ThemeColors.dusk
    @ObservationIgnored private var playback: Task<Void, Never>?

    init(voice: VoiceInput = VoiceInput()) { self.voice = voice }

    var showsAnimation: Bool { WidgetFace.showsAnimation(card: card, state: scene.state) }

    func select(_ next: WidgetScene) {
        playback?.cancel()
        playback = nil
        scene = next
        card = next.makeCard().map(wired)
        LiveTranscriptCenter.shared.endTakeNow()
        LocalModelStore.shared.downloadProgress = [:]
        if next.streamsTranscript { playback = Task { await SamplePlayback.streamTranscript() } }
        if next == .downloadingModel { playback = Task { await SamplePlayback.download() } }
    }

    func step(_ offset: Int) { select(scene.neighbor(offset)) }

    func show(_ next: WidgetStyle) {
        style = next
        isComparing = false
    }

    func replay() {
        replays += 1
        select(scene)
    }

    func press() {
        if let card {
            if card.kind == .error, !card.isExpanded { return setExpanded(true) }
            if card.hasActions, card.kind != .timedTake, card.kind != .transcript { return }
        }
        switch scene.state {
        case .idle, .paused: select(.recording)
        case .recording where card?.kind != .meeting, .listening: select(.paused)
        case .processing where card?.kind != .meeting, .processingStalled: select(.cancelled)
        case .speaking, .cancelled: select(.idle)
        case .starting, .startingSlowly, .recording, .processing: break
        }
    }

    func hear(_ source: VoiceInput.Source) {
        if source == .sample { showReaction() }
        Task { await voice.play(source) }
    }

    func useMicrophone() {
        showReaction()
        Task { await voice.startMicrophone() }
    }

    func shutDown() async {
        playback?.cancel()
        isFloating = false
        await voice.stopMicrophone()
    }

    private func showReaction() {
        if !scene.state.isVoiceReactive || !showsAnimation { select(.recording) }
    }

    private func setExpanded(_ expanded: Bool) { card?.isExpanded = expanded }

    private func wired(_ card: WidgetCard) -> WidgetCard {
        var card = card
        card.actions = card.actions.map { action in
            WidgetCard.Action(label: action.label, role: action.role) { [weak self] in
                guard let self else { return }
                guard action.role == .stop else { return select(.idle) }
                select(self.card?.kind == .meeting ? .meetingProcessing : .processing)
            }
        }
        if card.dismiss != nil { card.dismiss = { [weak self] in self?.select(.idle) } }
        if card.setExpanded != nil { card.setExpanded = { [weak self] in self?.setExpanded($0) } }
        return card
    }
}

@MainActor
enum SamplePlayback {
    private static let phrases = [
        "Move the design review to Thursday", "and tell the team I will bring the new widget motion",
        "so everyone can try it with their own voice", "before we decide which style ships first",
        "Then add a note about the quieter idle animation", "because it should stay calm next to the Dock",
    ]

    static func streamTranscript() async {
        let center = LiveTranscriptCenter.shared
        while !Task.isCancelled {
            center.beginTake()
            for phrase in phrases {
                let words = phrase.split(separator: " ")
                for count in 1...words.count {
                    center.ingest(partialText: words.prefix(count).joined(separator: " "), state: .preview)
                    guard await pause(0.21) else { return }
                }
                center.ingest(partialText: phrase, state: .locked)
                guard await pause(0.34) else { return }
            }
            guard await pause(2.4) else { return }
        }
    }

    static func download() async {
        while !Task.isCancelled {
            for step in 0...100 {
                LocalModelStore.shared.downloadProgress[WidgetScene.downloadID] = Double(step) / 100
                guard await pause(0.06) else { return }
            }
            guard await pause(1.2) else { return }
        }
    }

    private static func pause(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }
}
