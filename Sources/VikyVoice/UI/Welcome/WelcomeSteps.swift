import SwiftUI

struct WelcomeTalk<Content: View>: View {
    @Environment(\.stageUnit) private var unit
    let layout: WelcomeLayout
    let top: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 20 * unit) { content }
            .multilineTextAlignment(.center)
            .frame(width: min(1060 * unit, layout.size.width * 0.9))
            .frame(maxWidth: .infinity)
            .padding(.top, layout.y(top))
    }
}

struct WelcomeTitle: View {
    @Environment(\.stage) private var stage
    let text: String
    var role = StageTextRole.title

    init(_ text: String, role: StageTextRole = .title) {
        self.text = text
        self.role = role
    }

    var body: some View {
        Text(text)
            .stageText(role)
            .foregroundStyle(stage[.ink])
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct WelcomeLead: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    @Environment(\.multilineTextAlignment) private var alignment
    let text: String
    var isProblem = false

    init(_ text: String, isProblem: Bool = false) {
        self.text = text
        self.isProblem = isProblem
    }

    var body: some View {
        Text(text)
            .stageText(.lead)
            .foregroundStyle(stage[isProblem ? .danger : .text])
            .frame(maxWidth: 640 * unit, alignment: alignment == .leading ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct WelcomeAnswers<Content: View>: View {
    @Environment(\.stageUnit) private var unit
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 16 * unit) { content }.padding(.top, 10 * unit)
    }
}

struct WelcomeButtons<Content: View>: View {
    @Environment(\.stageUnit) private var unit
    @ViewBuilder let content: Content

    var body: some View {
        StageFlow(spacing: 16 * unit, lineSpacing: 12 * unit, isLeading: true) { content }
    }
}

struct WelcomeHello: View {
    @Environment(\.stageUnit) private var unit
    let model: WelcomeModel
    let layout: WelcomeLayout

    var body: some View {
        WelcomeTalk(layout: layout, top: 0.5) {
            WelcomeTitle("Hi, I’m Viky.", role: .hero).padding(.bottom, 24 * unit).welcomeEntrance(0)
            WelcomeLead("You talk, I type, in any app on your Mac. Give me two minutes and I’ll show you.")
                .welcomeEntrance(1)
            WelcomeAnswers { StageButton("Show me") { model.start() } }.welcomeEntrance(2)
        }
    }
}

struct WelcomeMicrophone: View {
    let model: WelcomeModel
    let layout: WelcomeLayout

    var body: some View {
        WelcomeTalk(layout: layout, top: 0.63) {
            if let obstacle = model.obstacle, obstacle == .paused || obstacle == .meeting {
                WelcomeObstacle(model: model, obstacle: obstacle)
            } else if model.isMicrophoneAllowed {
                WelcomeTitle("There you are!").welcomeEntrance(0)
                WelcomeLead(model.problem ?? "Say something and watch me move.", isProblem: model.problem != nil)
                    .welcomeEntrance(1)
                WelcomeAnswers { StageButton("Continue") { model.next() } }.welcomeEntrance(2)
            } else if model.isMicrophoneBlocked {
                WelcomeTitle("My microphone is off.").welcomeEntrance(0)
                WelcomeLead("Turn on Viky Voice in System Settings, under Privacy & Security, Microphone.")
                    .welcomeEntrance(1)
                answers("Open System Settings")
            } else {
                WelcomeTitle("I can’t hear you yet.").welcomeEntrance(0)
                WelcomeLead("I listen only while you dictate or record a meeting.").welcomeEntrance(1)
                answers("Allow the microphone")
            }
        }
    }

    private func answers(_ title: String) -> some View {
        WelcomeAnswers {
            StageButton(title) { model.allowMicrophone() }
            StageButton("Not now", kind: .answer) { model.next() }
        }
        .welcomeEntrance(2)
    }
}

struct WelcomeObstacle: View {
    let model: WelcomeModel
    let obstacle: WelcomeModel.Obstacle

    var body: some View {
        switch obstacle {
        case .paused:
            WelcomeTitle("I’m paused.")
            WelcomeAnswers {
                StageButton("Wake me up") { model.appState.togglePause() }
                StageButton("Not now", kind: .answer) { model.next() }
            }
        case .meeting:
            WelcomeTitle("I’m busy with your meeting.")
            WelcomeLead("You can try this when it’s over.")
            WelcomeAnswers { StageButton("Continue") { model.next() } }
        case .microphone:
            WelcomeTitle("I can’t hear you yet.")
            WelcomeAnswers {
                StageButton(model.isMicrophoneBlocked ? "Open System Settings" : "Allow the microphone") {
                    model.allowMicrophone()
                }
                StageButton("Not now", kind: .answer) { model.next() }
            }
        case .speech:
            EmptyView()
        }
    }
}

struct WelcomePrompt: View {
    @Environment(\.stage) private var stage
    let words: [SpokenWord]
    let spoken: Int
    let role: StageTextRole

    var body: some View {
        Text(line).stageText(role).fixedSize(horizontal: false, vertical: true)
    }

    private var line: AttributedString {
        var line = AttributedString()
        for (index, word) in words.enumerated() {
            if index > 0 { line += AttributedString(" ") }
            var piece = AttributedString(word.text)
            let color = stage[index < spoken ? .ink : role == .quote ? .unsaid : .label]
            piece.foregroundColor = word.isFiller ? color.opacity(0.5) : color
            if word.isFiller { piece.strikethroughStyle = .single }
            line += piece
        }
        return line
    }
}

struct WelcomeKeys: View {
    @Environment(\.stage) private var stage
    let model: WelcomeModel

    var body: some View {
        StageKeycaps(
            caps: DictationKeycaps.current(), isPressed: model.isTalking || model.appState.isListening
        ) { model.toggleTalking() }
    }
}

struct WelcomeFirstWords: View {
    private static let shortText = 90

    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let model: WelcomeModel
    let layout: WelcomeLayout

    var body: some View {
        WelcomeTalk(layout: layout, top: 0.33) {
            if let heard = model.heard[.firstWords] {
                WelcomeLead("Here’s what I typed.").welcomeEntrance(0)
                Text(heard.text)
                    .stageText(heard.text.count > Self.shortText ? .rewrite : .quote)
                    .foregroundStyle(stage[.ink])
                    .lineLimit(7)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 1020 * unit, minHeight: 150 * unit)
                WelcomeLead(WelcomeScript.speed(of: heard))
                WelcomeAnswers {
                    StageButton("Continue") { model.next() }
                    StageButton("Try again", kind: .answer, icon: "arrow.clockwise") { model.sayAgain() }
                }
            } else if let obstacle = model.obstacle, obstacle != .speech {
                WelcomeObstacle(model: model, obstacle: obstacle)
            } else {
                WelcomeLead(lead, isProblem: model.problem != nil).welcomeEntrance(0)
                WelcomePrompt(
                    words: model.script.words(for: .firstWords), spoken: model.spokenWords, role: .quote
                )
                .frame(maxWidth: 1020 * unit, minHeight: 150 * unit)
                .welcomeEntrance(1)
                if model.speech == .ready {
                    WelcomeKeys(model: model).padding(.top, 14 * unit).welcomeEntrance(2)
                    if let notice = model.cloud.notice { WelcomeLead(notice) }
                    WelcomeAnswers {
                        StageButton("Use other keys", kind: .answer) { model.sheet = .shortcut }
                        StageButton("Not now", kind: .answer) { model.next() }
                    }
                    .welcomeEntrance(3)
                } else {
                    WelcomeSpeechSetup(model: model).padding(.top, 14 * unit).welcomeEntrance(2)
                }
            }
        }
    }

    private var lead: String {
        if let problem = model.problem { return problem }
        guard model.speech == .ready else { return "I’m still learning to listen. Then you’ll tell me:" }
        return WelcomeTalkHint.text(for: model, idle: "tell me:")
    }
}

@MainActor
enum WelcomeTalkHint {
    static func text(for model: WelcomeModel, idle: String) -> String {
        if model.isTyping { return "Typing…" }
        switch (model.isTalking, model.hotkeyMode) {
        case (true, .hold): return "I’m listening. Let go when you’re done."
        case (true, .toggle): return "I’m listening. Press them again when you’re done."
        case (true, .voiceActivated): return "I’m listening. Stop talking when you’re done."
        case (false, .hold): return "Hold these keys and \(idle)"
        case (false, .toggle), (false, .voiceActivated): return "Press these keys and \(idle)"
        }
    }
}

struct WelcomeSpeechSetup: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let model: WelcomeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9 * unit) {
            switch model.speech {
            case .ready:
                EmptyView()
            case .checking:
                status("Looking for the speech model")
            case .downloading(let progress):
                status(Self.downloadLine(progress: progress, megabytes: model.modelMegabytes))
                StageProgress(fraction: progress)
                note("It runs on your Mac, so your voice stays here.")
                WelcomeButtons { links }
            case .failed(let message):
                Text(message).stageText(.status).foregroundStyle(stage[.danger])
                    .fixedSize(horizontal: false, vertical: true)
                note("Viky needs the internet once, to get the speech model\(size).")
                WelcomeButtons {
                    StageButton("Try again", kind: .soft) { model.prepareSpeech() }
                    links
                }
            case .needsKey:
                status("\(model.provider.label) needs an API key")
                StageButton("Add the key", kind: .soft) { model.sheet = .cloud }
                StageButton("Not now", kind: .answer) { model.next() }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(width: 420 * unit, alignment: .leading)
    }

    static func downloadLine(progress: Double, megabytes: Int?) -> String {
        guard let megabytes else { return "Getting the speech model, \(Int(progress * 100))%" }
        return "Getting the speech model, \(Int(progress * Double(megabytes))) of \(megabytes) MB"
    }

    private var size: String { model.modelMegabytes.map { " (\($0) MB)" } ?? "" }

    @ViewBuilder
    private var links: some View {
        StageButton("Use a cloud provider instead", kind: .soft) { model.sheet = .cloud }
        StageButton("Not now", kind: .answer) { model.next() }
    }

    private func status(_ text: String) -> some View {
        Text(text).stageText(.status).monospacedDigit().foregroundStyle(stage[.text])
    }

    private func note(_ text: String) -> some View {
        Text(text).stageText(.link).foregroundStyle(stage[.label]).fixedSize(horizontal: false, vertical: true)
    }
}

struct WelcomeTyping: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let model: WelcomeModel
    let layout: WelcomeLayout

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 18 * unit) { column }
                .frame(width: layout.size.width * 0.4, alignment: .leading)
                .padding(.leading, layout.x(0.07))
                .padding(.top, layout.y(0.42))
            ChatScene(
                friend: "Omar", question: "I’m here. Where are you?", draft: model.heard[.typing]?.text ?? ""
            )
            .frame(
                width: min(480 * unit, layout.size.width * 0.4),
                height: layout.y(0.7)
            )
            .padding(.leading, layout.x(0.53))
            .padding(.top, layout.y(0.14))
            .welcomeEntrance(1)
        }
    }

    @ViewBuilder
    private var column: some View {
        if model.heard[.typing] != nil {
            WelcomeTitle("I typed it for you.", role: .leftTitle)
            WelcomeLead("I do the same in mail, documents and code.")
            WelcomeAnswers {
                StageButton("Continue") { model.next() }
                StageButton("Try again", kind: .answer, icon: "arrow.clockwise") { model.sayAgain() }
            }
        } else if !model.isTypingAllowed {
            WelcomeTitle("May I type in your other apps?", role: .leftTitle).welcomeEntrance(0)
            WelcomeLead(
                model.askedForTyping
                    ? "Turn on Viky Voice in System Settings, under Privacy & Security, Accessibility."
                    : "macOS calls this Accessibility. Without it I copy the text and you paste it yourself."
            )
            .welcomeEntrance(1)
            WelcomeAnswers {
                StageButton(model.askedForTyping ? "Open System Settings" : "Allow typing") { model.allowTyping() }
                StageButton("Not now", kind: .answer) { model.next() }
            }
            .welcomeEntrance(2)
        } else if model.obstacle == nil {
            WelcomeTitle("Omar is waiting.", role: .leftTitle).welcomeEntrance(0)
            WelcomeLead(
                model.problem ?? WelcomeTalkHint.text(for: model, idle: "tell him:"),
                isProblem: model.problem != nil)
            WelcomePrompt(
                words: model.script.words(for: .typing), spoken: model.spokenWords, role: .leftQuote)
            WelcomeKeys(model: model).padding(.top, 8 * unit)
            StageButton("Not now", kind: .answer) { model.next() }
        } else {
            WelcomeTitle("Now I can type for you.", role: .leftTitle).welcomeEntrance(0)
            WelcomeLead("Put the cursor where you want the words and talk.").welcomeEntrance(1)
            WelcomeAnswers { StageButton("Continue") { model.next() } }.welcomeEntrance(2)
        }
    }
}

struct WelcomeRewriteStep: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    @Bindable var model: WelcomeModel
    let layout: WelcomeLayout

    var body: some View {
        WelcomeTalk(layout: layout, top: 0.24) {
            WelcomeTitle("Say it once. I’ll write it your way.").welcomeEntrance(0)
            WelcomeLead(WelcomeScript.rewriteSource).welcomeEntrance(1)
            StageChips(
                label: "Rewrite as", options: WelcomeRewrite.allCases.map { ($0.rawValue, $0) },
                selection: $model.rewrite
            )
            .welcomeEntrance(2)
            Text(model.script.text(for: model.rewrite))
                .stageText(.rewrite)
                .foregroundStyle(stage[.ink])
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 820 * unit, minHeight: 254 * unit)
                .id(model.rewrite)
                .transition(.opacity)
                .welcomeEntrance(3)
            StageButton("Continue") { model.next() }.welcomeEntrance(4)
        }
        .animation(.easeOut(duration: 0.18), value: model.rewrite)
    }
}

struct WelcomeMore: View {
    @Environment(\.stageUnit) private var unit
    @Bindable var model: WelcomeModel
    let layout: WelcomeLayout

    var body: some View {
        WelcomeTalk(layout: layout, top: 0.24) {
            StageTells(
                lead: "I also", options: WelcomeScene.allCases.map { ($0.rawValue, $0) }, selection: $model.scene
            )
            .frame(maxWidth: 940 * unit)
            .welcomeEntrance(0)
            Group {
                switch model.scene {
                case .meetings: MeetingScene()
                case .agents: AgentsScene()
                case .offline: OfflineScene()
                }
            }
            .multilineTextAlignment(.leading)
            .frame(width: 600 * unit)
            .frame(minHeight: 296 * unit)
            .id(model.scene)
            .transition(.opacity)
            .welcomeEntrance(1)
            StageButton("Continue") { model.next() }.welcomeEntrance(2)
        }
        .animation(.easeOut(duration: 0.18), value: model.scene)
    }
}

struct WelcomeLook: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.stageUnit) private var unit
    @Environment(\.welcomeAnimates) private var animates
    @AppStorage(SettingsKeys.folioColors) private var folioColors = SettingsDefaults.folioColors.rawValue
    @AppStorage(SettingsKeys.prismColors) private var prismColors = SettingsDefaults.prismColors.rawValue
    @AppStorage(SettingsKeys.appearanceMode) private var appearanceMode = SettingsDefaults.appearanceMode
    @AppStorage(SettingsKeys.widgetStyle) private var widgetStyle = SettingsDefaults.widgetStyle
    @Bindable var model: WelcomeModel
    let layout: WelcomeLayout
    @Binding var recolorOrigin: CGPoint?

    var body: some View {
        let options = theme.id.colorOptions
        ZStack(alignment: .topLeading) {
            WelcomeTalk(layout: layout, top: 0.09) {
                WelcomeTitle("What should I wear?").welcomeEntrance(0)
            }
            HStack(spacing: 16 * unit) {
                ForEach(options.prefix(2)) { swatch($0) }
                Color.clear.frame(width: 300 * unit, height: 1)
                ForEach(options.dropFirst(2)) { swatch($0) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, layout.y(0.45) - 84 * unit)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Colors")
            .welcomeEntrance(1)
            VStack(spacing: 22 * unit) {
                HStack(spacing: 34 * unit) {
                    HStack(spacing: 14 * unit) {
                        ForEach(WidgetStyle.allCases) { style in
                            StageWidgetPod(style: style, isSelected: style == widgetStyle, animates: animates) {
                                widgetStyle = style
                                StatusWidgetController.shared.refreshStyle()
                            }
                        }
                    }
                    StageSegments(
                        options: [
                            ("Light", "sun.max", AppearanceMode.light), ("Dark", "moon", AppearanceMode.dark),
                        ],
                        selection: colorScheme == .dark ? .dark : .light
                    ) { mode in
                        recolorOrigin = CGPoint(x: layout.x(0.68), y: layout.y(0.76))
                        appearanceMode = mode
                    }
                }
                StageButton("Perfect") { model.next() }
                if model.canOpenAtLogin {
                    StageSwitch(title: "Open Viky when I log in", isOn: $model.opensAtLogin)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, layout.y(0.74))
            .welcomeEntrance(2)
        }
    }

    private func swatch(_ colors: ThemeColors) -> some View {
        StageSwatch(colors: colors, isSelected: colors == theme.colors) {
            let index = CGFloat(theme.id.colorOptions.firstIndex(of: colors) ?? 0)
            let offset = index < 2 ? -407 + index * 166 : 241 + (index - 2) * 166
            recolorOrigin = CGPoint(
                x: layout.size.width / 2 + offset * unit, y: layout.y(0.45))
            switch colors.theme {
            case .folio: folioColors = colors.rawValue
            case .prism: prismColors = colors.rawValue
            }
        }
    }
}
