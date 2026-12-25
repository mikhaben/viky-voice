import AppKit
import SwiftUI

private struct StageCard: ViewModifier {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius * unit, style: .continuous)
        content
            .background(stage[.card], in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(stage[.rim], lineWidth: 1) }
            .background { shape.fill(stage[.card]).shadow(color: stage[.shadow], radius: 24 * unit, y: 18 * unit) }
    }
}

extension View {
    func stageCard(radius: CGFloat = 22) -> some View { modifier(StageCard(radius: radius)) }
}

struct StageCaret: View {
    @Environment(\.stage) private var stage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let height: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.55)) { context in
            let isOn = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.55).isMultiple(of: 2)
            Capsule().fill(stage[.cardInk]).frame(width: 2.5, height: height).opacity(isOn ? 1 : 0)
        }
        .accessibilityHidden(true)
    }
}

struct ChatScene: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let friend: String
    let question: String
    let draft: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10 * unit) {
                Text(friend.prefix(1))
                    .stageText(.status)
                    .foregroundStyle(stage[.ink])
                    .frame(width: 30 * unit, height: 30 * unit)
                    .background(stage[.stage], in: Circle())
                Text(friend).stageText(.chatHeader).foregroundStyle(stage[.cardText])
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18 * unit)
            .padding(.vertical, 14 * unit)
            Rectangle().fill(stage[.cardDivider]).frame(height: 1)
            Spacer(minLength: 12 * unit)
            Text(question)
                .stageText(.chat)
                .foregroundStyle(stage[.cardText])
                .padding(.horizontal, 15 * unit)
                .padding(.vertical, 10 * unit)
                .background(
                    stage[.cardControl],
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: 18 * unit, bottomLeadingRadius: 5 * unit,
                        bottomTrailingRadius: 18 * unit, topTrailingRadius: 18 * unit, style: .continuous)
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18 * unit)
            box.padding([.horizontal, .bottom], 14 * unit)
        }
        .stageCard(radius: 30)
        .accessibilityElement(children: .combine)
    }

    private var box: some View {
        let shape = RoundedRectangle(cornerRadius: 17 * unit, style: .continuous)
        return HStack(alignment: .bottom, spacing: 2) {
            if !draft.isEmpty {
                Text(draft)
                    .stageText(.chat)
                    .foregroundStyle(stage[.cardText])
                    .fixedSize(horizontal: false, vertical: true)
            }
            StageCaret(height: 20 * unit).padding(.bottom, 4 * unit)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16 * unit)
        .padding(.vertical, 12 * unit)
        .frame(maxWidth: .infinity, minHeight: 92 * unit, alignment: .topLeading)
        .overlay { shape.strokeBorder(stage[.cardDivider], lineWidth: 1.5) }
    }
}

struct MeetingScene: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit

    var body: some View {
        let voices = MeetingSpeakerPalette.colors(for: theme, scheme: colorScheme)
        VStack(alignment: .leading, spacing: 14 * unit) {
            line("You", "Can we launch on the ninth?", voices[0])
            line("Nina", "Yes. I only need the final screenshots.", voices[1])
            line("Omar", "You’ll have them on Wednesday.", voices[2])
            line("Notes", "Launch on January 9. Omar sends the screenshots on Wednesday.", stage[.cardInk])
                .padding(.horizontal, 16 * unit)
                .padding(.vertical, 12 * unit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    stage[.cardControl], in: RoundedRectangle(cornerRadius: 15 * unit, style: .continuous))
        }
        .padding(.horizontal, 22 * unit)
        .padding(.vertical, 20 * unit)
        .frame(maxWidth: .infinity, alignment: .leading)
        .stageCard()
        .accessibilityElement(children: .combine)
    }

    private func line(_ name: String, _ text: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).stageText(.callName).foregroundStyle(color)
            Text(text).stageText(.call).foregroundStyle(stage[.cardText])
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AgentsScene: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit

    var body: some View {
        VStack(spacing: 16 * unit) {
            VStack(alignment: .leading, spacing: 10 * unit) {
                HStack(spacing: 9 * unit) {
                    AgentLogo(agent: .claudeCode).frame(width: 22 * unit, height: 22 * unit)
                    Text("Claude Code").stageText(.callName).foregroundStyle(stage[.cardText])
                }
                Text("› When an upload fails, retry it three times. Then show the error next to the file.")
                    .foregroundStyle(stage[.cardText])
                Text("Done. I added a test for it too.").foregroundStyle(stage[.cardLabel])
            }
            .font(.system(size: 14 * unit, weight: .medium, design: .monospaced))
            .lineSpacing(5 * unit)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20 * unit)
            .padding(.vertical, 18 * unit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .stageCard()
            HStack(spacing: 10 * unit) {
                ForEach(AgentLogo.Agent.allCases.filter { $0 != .claudeCode }, id: \.self) { agent in
                    AgentLogo(agent: agent)
                        .frame(width: 24 * unit, height: 24 * unit)
                        .padding(11 * unit)
                        .stageCard(radius: 14)
                        .help(agent.name)
                }
            }
        }
    }
}

struct AgentLogo: View {
    enum Agent: String, CaseIterable {
        case claudeCode = "claudecode-color"
        case codex = "codex-color"
        case cursor
        case gemini = "geminicli-color"
        case copilot = "githubcopilot"
        case openCode = "opencode"

        var name: String {
            switch self {
            case .claudeCode: "Claude Code"
            case .codex: "Codex"
            case .cursor: "Cursor"
            case .gemini: "Gemini CLI"
            case .copilot: "GitHub Copilot"
            case .openCode: "OpenCode"
            }
        }

        fileprivate var isTemplate: Bool { !rawValue.hasSuffix("-color") }
    }

    @Environment(\.stage) private var stage
    let agent: Agent

    @MainActor private static var images: [Agent: NSImage] = [:]

    var body: some View {
        Image(nsImage: Self.image(agent))
            .resizable()
            .scaledToFit()
            .foregroundStyle(stage[.cardText])
            .accessibilityLabel(agent.name)
    }

    @MainActor
    static func image(_ agent: Agent) -> NSImage {
        if let cached = images[agent] { return cached }
        let url = ThemeGrain.resourceBundle?.url(forResource: "agent-\(agent.rawValue)", withExtension: "svg")
        let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
        image.isTemplate = agent.isTemplate
        images[agent] = image
        return image
    }
}

struct OfflineScene: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit

    var body: some View {
        VStack(alignment: .leading, spacing: 14 * unit) {
            HStack(spacing: 9 * unit) {
                Image(systemName: "wifi.slash")
                Text("No internet")
            }
            .stageText(.status)
            .foregroundStyle(stage[.cardLabel])
            HStack(alignment: .bottom, spacing: 2) {
                Text("Draft of the talk: start with the story about the lighthouse.")
                    .stageText(.draft)
                    .foregroundStyle(stage[.cardText])
                    .fixedSize(horizontal: false, vertical: true)
                StageCaret(height: 22 * unit).padding(.bottom, 3 * unit)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 22 * unit)
        .padding(.vertical, 20 * unit)
        .frame(maxWidth: .infinity, alignment: .leading)
        .stageCard()
        .accessibilityElement(children: .combine)
    }
}
