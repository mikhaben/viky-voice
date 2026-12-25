import SwiftUI

struct ControlDeck: View {
    let model: StudioModel

    var body: some View {
        VStack(spacing: 14) {
            Picker("Group", selection: group) {
                ForEach(WidgetScene.groups) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            HStack(spacing: 8) {
                ForEach(model.scene.group.scenes) { scene in
                    Button {
                        if scene == model.scene { model.replay() } else { model.select(scene) }
                    } label: {
                        Text(scene.title)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .fixedSize()
                            .frame(maxWidth: 170)
                            .frame(height: 38)
                    }
                    .buttonStyle(TileStyle(isSelected: scene == model.scene))
                    .accessibilityAddTraits(scene == model.scene ? .isSelected : [])
                }
            }
            VoiceBar(model: model).padding(.top, 8)
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .background(.white.opacity(model.isDark ? 0.035 : 0.55))
        .overlay(alignment: .top) { Divider() }
    }

    private var group: Binding<String> {
        Binding {
            model.scene.group.id
        } set: { id in
            guard let group = WidgetScene.groups.first(where: { $0.id == id }) else { return }
            model.select(group.lead)
        }
    }
}

private struct VoiceBar: View {
    private enum Choice: Hashable { case sample, quiet, microphone }

    let model: StudioModel

    var body: some View {
        HStack(spacing: 20) {
            Picker("Voice", selection: choice) {
                Text("Sample voice").tag(Choice.sample)
                Text("Silence").tag(Choice.quiet)
                Text("Microphone").tag(Choice.microphone)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if let problem {
                Label(problem, systemImage: "mic.slash")
                    .foregroundStyle(WidgetCardMetrics.alert)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LevelTrace(voice: model.voice, isLive: isLive, isMoving: model.voice.isSounding)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            }
            if isLive {
                Text(deviceName).foregroundStyle(.secondary).lineLimit(1)
                Button {
                    model.hear(.quiet)
                } label: {
                    Label("Stop microphone", systemImage: "stop.fill").fontWeight(.semibold)
                }
                .buttonStyle(StopStyle())
            }
        }
        .frame(height: 36)
    }

    private var isLive: Bool { model.voice.microphone.isOpen }

    private var choice: Binding<Choice> {
        Binding {
            if isLive { return .microphone }
            return model.voice.source == .sample ? .sample : .quiet
        } set: { choice in
            switch choice {
            case .sample: model.hear(.sample)
            case .quiet: model.hear(.quiet)
            case .microphone: model.useMicrophone()
            }
        }
    }

    private var deviceName: String {
        if case .live(let name) = model.voice.microphone { name } else { "Starting" }
    }

    private var problem: String? {
        switch model.voice.microphone {
        case .denied: "Allow the terminal that ran make studio in System Settings > Privacy & Security > Microphone."
        case .failed(let reason): reason
        case .off, .starting, .live: nil
        }
    }
}
