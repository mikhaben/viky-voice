import AVFoundation
import AppKit
import Foundation
import KeyboardShortcuts
import QuartzCore
import SwiftUI

/// The Centered Card onboarding UI: a violet radial-glow stage with a fixed 430 pt content column
/// (directly on the window's glass — no nested card chrome) showing one step at a time, with dot
/// progress and Back/Continue. Structure and copy port the design study's variant B; components
/// come from GlassKit (`cs*` palette, `glassChrome`, `PopupControl`, `GlassTextField`,
/// `GlassButton`), reusing the app's real widget renderer for the widget step.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    let onClose: () -> Void

    var body: some View {
        ZStack {
            // The whole stage drags the window (controls layered above keep their clicks) — a
            // borderless window otherwise has nothing to grab.
            WindowDragHandle()
            RadialGradient(
                colors: [Color.onbVoice.opacity(0.12), .clear],
                center: UnitPoint(x: 0.5, y: -0.08), startRadius: 0, endRadius: 480
            )
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                OnboardingHeader(
                    skipDisabled: model.verifying,
                    onSkip: { model.skip() },
                    onClose: onClose)
                Spacer(minLength: 0)
                // Card-less, the column width is invisible chrome — so the dense widget step
                // simply takes more of it than the text-led steps.
                OnboardingCard(model: model)
                    .frame(width: model.step == .widget ? 560 : 430)
                Spacer(minLength: 0)
            }
        }
        .frame(width: 760, height: 520)
        .glassChrome(radius: 16)
    }
}

private struct OnboardingHeader: View {
    let skipDisabled: Bool
    let onSkip: () -> Void
    let onClose: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            // Spacing 0: the ghost button carries its own 12pt padding, so the default gap would
            // strand the close glyph away from it.
            HStack(spacing: 0) {
                Text("Viky Voice")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.csTitle)
                Spacer()
                // Skip leaves for good; the close glyph beside it only dismisses this run.
                OnbGhostButton(title: "Skip setup", disabled: skipDisabled, action: onSkip)
                GhostIconButton(systemName: "xmark", hoverTint: .csRed, action: onClose)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            GlassDivider()
        }
    }
}

private struct OnboardingCard: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepBody
            OnboardingFooter(model: model)
        }
        // No card chrome: the window itself is glass, so the step content sits directly on it —
        // a nested filled card read as glass-on-glass.
        .padding(EdgeInsets(top: 30, leading: 30, bottom: 22, trailing: 30))
    }

    @ViewBuilder private var stepBody: some View {
        switch model.step {
        case .welcome: WelcomeStepView()
        case .mic: MicStepView()
        case .paste: PasteStepView(model: model)
        case .hotkey: HotkeyStepView()
        case .engine: EngineStepView(model: model)
        case .widget: WidgetStepView()
        case .tryIt: TryStepView(model: model)
        case .done: DoneStepView(model: model)
        }
    }
}

private struct OnboardingFooter: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        HStack {
            OnbGhostButton(title: "Back", disabled: model.step.isFirst) { model.back() }
            Spacer()
            // Every forward-nav path (dots included) routes through `requestForward`, and freezes
            // while a key probe is in flight so the verified snapshot can't drift.
            ProgressDots(current: model.step) { model.requestForward(to: $0) }
                .disabled(model.verifying)
            Spacer()
            HStack(spacing: 8) {
                if model.verifying {
                    ProgressView().controlSize(.small)
                }
                GlowButton(model.step.isLast ? "Finish" : "Continue") {
                    model.requestForward(to: model.step.next)
                }
                .disabled(model.verifying)
                .opacity(model.verifying ? 0.6 : 1)
            }
        }
        .padding(.top, 4)
    }
}

// MARK: - Steps

private struct WelcomeStepView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                eyebrow: OnboardingStep.welcome.eyebrow,
                heading: "Press a key. Speak.\nIt's typed.",
                sub:
                    "Viky Voice lives in your menu bar. Hold one shortcut, say what you mean, and your words appear right at your cursor — in any app."
            )
            HStack(spacing: 10) {
                KeycapRow()
                Text("→").foregroundStyle(Color.csFaint)
                if let butterfly = BrandAssets.butterfly {
                    // The brand mark, violet-tinted — SVG, so it scales cleanly at this size.
                    Image(nsImage: butterfly)
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                        .foregroundStyle(Color.onbVoice)
                } else {
                    Image(systemName: "waveform").font(.system(size: 18)).foregroundStyle(Color.onbVoice)
                }
                Text("→").foregroundStyle(Color.csFaint)
                HStack(spacing: 2) {
                    Text("the quick brown fox").font(.system(size: 11.5)).foregroundStyle(Color.csTitle)
                    Rectangle().fill(Color.onbVoice).frame(width: 1.5, height: 13)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Color.csWell, in: .rect(cornerRadius: 8, style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 6)
        }
    }
}

private struct MicStepView: View {
    private let permissions = PermissionsMonitor.shared
    @State private var tick = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                eyebrow: OnboardingStep.mic.eyebrow,
                heading: "Let Viky Voice hear you",
                sub:
                    "We only record when you trigger your shortcut. Audio stays on your Mac unless you later pick a cloud engine."
            )
            PermissionRow(
                icon: "mic.fill", label: "Microphone", explainer: "Required for dictation",
                state: OnboardingPermission.mic(AVCaptureDevice.authorizationStatus(for: .audio)),
                skippable: false,
                grant: { permissions.requestMic() },
                openSettings: { permissions.openMicSettings() })
        }
        .task {
            // Re-read the live authorization status while this step is visible so an in-app
            // allow/deny reflects immediately (the status isn't itself observable).
            while !Task.isCancelled {
                permissions.refresh()
                tick &+= 1
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }
}

private struct PasteStepView: View {
    @Bindable var model: OnboardingModel
    private let permissions = PermissionsMonitor.shared
    @State private var tick = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                eyebrow: OnboardingStep.paste.eyebrow,
                heading: "Let it paste for you",
                sub:
                    "Viky Voice presses ⌘V so your transcript drops straight in. Skip it and we'll still copy every transcript to your clipboard — you just paste it yourself."
            )
            PermissionRow(
                icon: "command", label: "Accessibility", explainer: "Types ⌘V at your cursor",
                state: OnboardingPermission.paste(granted: permissions.pasteGranted, prompted: model.pastePrompted),
                skippable: true,
                grant: {
                    model.pastePrompted = true
                    permissions.requestPaste()
                },
                openSettings: { permissions.openAccessibilitySettings() })
        }
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                tick &+= 1
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }
}

private struct HotkeyStepView: View {
    @AppStorage(SettingsKeys.hotkeyMode) private var hotkeyMode = SettingsDefaults.hotkeyMode
    @State private var hint: String?
    @State private var activeRecorder: KeyboardShortcuts.Name?
    /// Bumped when a capture session ends, so the keycaps re-read the (non-observable) shortcut.
    @State private var capsRefresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                eyebrow: OnboardingStep.hotkey.eyebrow,
                heading: "Your dictation key",
                sub: "The default steers clear of the F-row's media keys. Change it, then pick how it triggers.")
            HStack(spacing: 12) {
                KeycapRow().id(capsRefresh)
                ShortcutRecorder(name: .dictate, hint: $hint, activeName: $activeRecorder)
            }
            .onChange(of: activeRecorder) { _, newValue in
                if newValue == nil { capsRefresh += 1 }  // capture ended → refresh the keycaps
            }
            // The recorder reports rejected combos (bare keys, Shift-only) through `hint` — without
            // rendering it, a refused shortcut looks like the control silently ignoring the user.
            if let hint {
                Text(hint)
                    .font(.system(size: 11.5)).foregroundStyle(Color.csRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                EyebrowLabel("Trigger mode")
                OnbSegmented(
                    options: [("Hold", HotkeyMode.hold), ("Toggle", .toggle), ("Voice-activated", .voiceActivated)],
                    selection: $hotkeyMode)
                Text(modeBlurb)
                    .font(.system(size: 12.5)).foregroundStyle(Color.csFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: hotkeyMode) { _, mode in
            StatusMenuSelectors.shared.appState?.hotkeyModeDidChange(to: mode)
        }
    }

    private var modeBlurb: String {
        switch hotkeyMode {
        case .hold: "Hold the key while you speak, release to transcribe."
        case .toggle: "Tap once to start, tap again to stop."
        case .voiceActivated: "Viky Voice arms itself and starts when it hears your voice."
        }
    }
}

private struct EngineStepView: View {
    @Bindable var model: OnboardingModel
    private let store = LocalModelStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepHeader(
                eyebrow: OnboardingStep.engine.eyebrow,
                heading: "Pick how it listens",
                sub: "Cloud is fastest to set up; on-device keeps every word on your Mac.",
                optionalTag: true)
            HStack(spacing: 10) {
                modeCard(.cloud, icon: "cloud.fill", title: "Cloud", note: "Fastest setup")
                modeCard(.local, icon: "cpu", title: "On-device", note: "Private, on your Mac")
            }
            if model.engineMode == .cloud { cloudControls } else { localControls }
            privacyLine
        }
    }

    private func modeCard(_ mode: OnboardingEngineMode, icon: String, title: String, note: String) -> some View {
        let selected = model.engineMode == mode
        return Button {
            model.engineMode = mode
            model.engineTouched = true
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: icon).font(.system(size: 12)).foregroundStyle(
                        selected ? Color.onbVoice : Color.csLabel)
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.csTitle)
                }
                Text(note).font(.system(size: 10.5)).foregroundStyle(Color.csFaint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(Color.csCard, in: .rect(cornerRadius: 10, style: .continuous))
            // Selection reads as the violet highlight everywhere in the tour — border here,
            // filled pill in the segmented control.
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.csVoice : Color.csBorder))
        }
        .buttonStyle(.plain)
        .pointerOnHover()
        .focusEffectDisabled()
    }

    private var cloudControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            PopupControl(
                options: OnboardingModel.cloudProviders.map { ($0.label, $0) }, selection: $model.cloudProvider
            )
            .onChange(of: model.cloudProvider) { _, _ in model.engineTouched = true }
            GlassTextField(placeholder: "sk-…", text: $model.apiKeyDraft, isSecure: true, leadingIcon: "key")
                .onChange(of: model.apiKeyDraft) { _, _ in model.engineTouched = true }
            if let error = model.engineError {
                Text(error)
                    .font(.system(size: 11.5)).foregroundStyle(Color.csRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Freeze the provider/key controls while a probe runs so the snapshot it validated can't
        // drift out from under the post-await re-check.
        .disabled(model.verifying)
    }

    private var localControls: some View {
        let progress = store.downloadProgress[model.localModelID]
        let downloaded = store.downloadedModelIDs.contains(model.localModelID)
        let error = store.downloadErrors[model.localModelID]
        return VStack(alignment: .leading, spacing: 8) {
            PopupControl(
                options: LocalModelStore.models.map { ("\($0.displayName) · \($0.sizeLabel)", $0.id) },
                selection: $model.localModelID
            )
            .onChange(of: model.localModelID) { _, _ in model.engineTouched = true }
            if downloaded {
                Label("Downloaded", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.csOk)
            } else if let progress {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress).tint(Color.onbVoice)
                    Text("Downloading · \(Int(progress * 100))%").font(.system(size: 10.5)).foregroundStyle(
                        Color.csFaint)
                    Text("Keep Viky Voice running until the download finishes — closing this window is fine.")
                        .font(.system(size: 10.5)).foregroundStyle(Color.csFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    GlassButton("Cancel download") { store.cancelDownload(model.localModelID) }
                }
            } else {
                GlassButton("Download model", systemImage: "arrow.down.circle") {
                    model.engineTouched = true
                    Task { await store.download(model.localModelID) }
                }
                if let error {
                    Text(error).font(.system(size: 10.5)).foregroundStyle(Color.csRed).lineLimit(2)
                }
            }
        }
    }

    private var privacyLine: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(Color.onbSpeaking)
            Text("Cloud engines send your audio to the provider you choose. On-device sends nothing.")
                .font(.system(size: 12.5)).foregroundStyle(Color.csFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WidgetStepView: View {
    @AppStorage(SettingsKeys.widgetStyle) private var widgetStyle = SettingsDefaults.widgetStyle
    @State private var demoState: WidgetVisualState = .recording

    private let chips: [(state: WidgetVisualState, name: String)] = [
        (.idle, "Idle"), (.recording, "Recording"), (.processing, "Processing"), (.speaking, "Speaking"),
    ]

    var body: some View {
        let fitted = OnboardingWidgetPreview.fit(widgetStyle.widgetSize, in: CGSize(width: 104, height: 72))
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                eyebrow: OnboardingStep.widget.eyebrow,
                heading: "Meet your voice widget",
                sub:
                    "A tiny always-on panel shows what the app is doing. Its color tells you the state."
            )
            HStack(spacing: 18) {
                OnboardingWidgetPreview(style: widgetStyle, state: demoState)
                    .frame(width: fitted.width, height: fitted.height)
                    .frame(width: 120, height: 100)
                    .background(Color.csWell, in: .rect(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 12) {
                    stateChips
                    (Text("Left-click").font(.system(size: 12.5, weight: .semibold)).foregroundColor(.csTitle)
                        + Text(" to record, pause or resume. ").font(.system(size: 12.5)).foregroundColor(
                            .csFaint)
                        + Text("Right-click").font(.system(size: 12.5, weight: .semibold)).foregroundColor(.csTitle)
                        + Text(" to stop or cancel.").font(.system(size: 12.5)).foregroundColor(.csFaint))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                EyebrowLabel("Widget style")
                styleGrid
            }
        }
    }

    private var stateChips: some View {
        HStack(spacing: 8) {
            ForEach(chips, id: \.name) { chip in
                let selected = chip.state == demoState
                let color = WidgetAnimationPalette.color(for: chip.state, style: widgetStyle)
                Button {
                    demoState = chip.state
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Color(nsColor: color.nsColor)).frame(width: 8, height: 8)
                        Text(chip.name).font(.system(size: 11, weight: .medium))
                            .fixedSize()  // never wrap a state name mid-word
                    }
                    .foregroundStyle(selected ? Color.csTitle : Color.csLabel)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.csWell, in: .rect(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(selected ? Color.csVoice : Color.csBorder))
                }
                .buttonStyle(.plain)
                .pointerOnHover()
                .focusEffectDisabled()
            }
        }
    }

    private var styleGrid: some View {
        HStack(spacing: 7) {
            ForEach(WidgetStyle.allCases) { style in
                let selected = style == widgetStyle
                Button {
                    widgetStyle = style
                    StatusWidgetController.shared.refreshStyle()
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: Self.glyph(style)).font(.system(size: 15))
                            .foregroundStyle(Color.onbVoice).frame(height: 26)
                        Text(style.label).font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(selected ? Color.csTitle : Color.csLabel)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9).padding(.horizontal, 4)
                    .background(Color.csWell, in: .rect(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(selected ? Color.csVoice : Color.csBorder))
                }
                .buttonStyle(.plain)
                .pointerOnHover()
                .focusEffectDisabled()
            }
        }
    }

    private static func glyph(_ style: WidgetStyle) -> String {
        switch style {
        case .fluid: "drop.fill"
        case .matrix: "circle.grid.3x3.fill"
        case .voiceBars: "chart.bar.fill"
        case .voiceWave: "waveform.path"
        case .ember: "circle"
        }
    }
}

private struct TryStepView: View {
    @Bindable var model: OnboardingModel
    @FocusState private var focused: Bool

    var body: some View {
        let tried = model.didTryDictation
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                eyebrow: OnboardingStep.tryIt.eyebrow,
                heading: tried ? "Nicely done." : "Say something",
                sub: tried
                    ? "That's exactly how every dictation feels — anywhere you can type."
                    : "Click into the field, hold the shortcut, and read this line aloud.")
            HStack(spacing: 10) {
                KeycapRow()
                Text("and read aloud…").font(.system(size: 12.5)).foregroundStyle(Color.csFaint)
            }
            HStack(alignment: .top, spacing: 8) {
                TextField("Your words will appear right here…", text: $model.tryText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.csTitle)
                    .focused($focused)
                    .lineLimit(2...3)
                if tried {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.csOk)
                }
            }
            .padding(12)
            .frame(minHeight: 66, alignment: .topLeading)
            .background(Color.csWell, in: .rect(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(tried ? Color.csOk.opacity(0.5) : Color.csBorder))
            // Paste permission skipped → delivery is clipboard-only and the field never fills by
            // itself; without this hint the step dead-ends for exactly the user it should teach.
            if !PermissionsMonitor.shared.pasteGranted {
                Text(
                    "Paste permission is off, so your words land on the clipboard instead — click the box and press ⌘V to drop them in."
                )
                .font(.system(size: 11.5)).foregroundStyle(Color.csFaint)
                .fixedSize(horizontal: false, vertical: true)
            }
            if tried {
                OnbGhostButton(title: "Clear and try again") { model.tryText = "" }
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .onAppear { focused = true }
    }
}

private struct DoneStepView: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                eyebrow: OnboardingStep.done.eyebrow,
                heading: "That's the whole app",
                sub: "Everything else lives behind the menu-bar icon. Nothing more to learn.")
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Launch at login").font(.system(size: 12.5, weight: .medium)).foregroundStyle(
                            Color.csTitle)
                        Text("Have Viky Voice ready every time you sign in").font(.system(size: 10.5)).foregroundStyle(
                            Color.csFaint)
                    }
                    Spacer()
                    SettingsToggle(isOn: $model.launchAtLoginDraft)
                }
                .padding(.horizontal, 15).padding(.vertical, 13)
                GlassDivider()
                Text("Find settings, history, and this tour again from the menu-bar icon → Settings → General.")
                    .font(.system(size: 12.5)).foregroundStyle(Color.csFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 15).padding(.vertical, 13)
            }
            .background(Color.csCard, in: .rect(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.csBorder))
        }
    }
}

// MARK: - Shared atoms

private struct StepHeader: View {
    let eyebrow: String
    let heading: String
    let sub: String
    var optionalTag: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(eyebrow.uppercased())
                .font(.system(size: 9, weight: .semibold)).tracking(0.5)
                .foregroundStyle(Color.csFaint)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(heading)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.csTitle)
                    .fixedSize(horizontal: false, vertical: true)
                if optionalTag { OptionalTag() }
            }
            Text(sub)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.csFaint)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct EyebrowLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .semibold)).tracking(0.5)
            .foregroundStyle(Color.csFaint)
    }
}

private struct OptionalTag: View {
    var body: some View {
        Text("OPTIONAL")
            .font(.system(size: 9, weight: .semibold)).tracking(0.4)
            .foregroundStyle(Color.csFaint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.csBorder))
    }
}

private struct Keycap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(Color.csTitle)
            .padding(.horizontal, text.count > 1 ? 8 : 0)
            .frame(minWidth: 26, minHeight: 26)
            .background(Color.csWell, in: .rect(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.csBorder))
    }
}

/// Renders the live `.dictate` shortcut as separate keycaps (⌃ + ⌥ + Space). Modifier glyphs each
/// get their own cap; the trailing key text gets a wider cap.
private struct KeycapRow: View {
    var body: some View {
        HStack(spacing: 6) {
            let caps = Self.dictateCaps()
            ForEach(Array(caps.enumerated()), id: \.offset) { index, cap in
                Group {
                    if index > 0 {
                        Text("+").font(.system(size: 12)).foregroundStyle(Color.csFaint)
                    }
                    Keycap(text: cap)
                }
            }
        }
    }

    static func dictateCaps() -> [String] {
        guard let shortcut = KeyboardShortcuts.getShortcut(for: .dictate) else { return ["⌃", "⌥", "Space"] }
        let description = "\(shortcut)"
        let modifierGlyphs: Set<Character> = ["⌃", "⌥", "⇧", "⌘", "⇪"]
        var caps: [String] = []
        var key = ""
        for character in description {
            if key.isEmpty, modifierGlyphs.contains(character) {
                caps.append(String(character))
            } else {
                key.append(character)
            }
        }
        if !key.isEmpty { caps.append(key) }
        return caps.isEmpty ? [description] : caps
    }
}

private struct PermissionRow: View {
    let icon: String
    let label: String
    let explainer: String
    let state: PermissionDisplayState
    let skippable: Bool
    let grant: () -> Void
    let openSettings: () -> Void

    var body: some View {
        HStack(spacing: 11) {
            iconTile
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.csTitle)
                    if skippable { OptionalTag() }
                }
                Text(explainer).font(.system(size: 10.5)).foregroundStyle(Color.csFaint)
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.csCard, in: .rect(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.csBorder))
    }

    private var iconTile: some View {
        let colors = tileColors
        return Image(systemName: state == .granted ? "checkmark" : icon)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(colors.foreground)
            .frame(width: 34, height: 34)
            .background(colors.background, in: .rect(cornerRadius: 8, style: .continuous))
    }

    private var tileColors: (background: Color, foreground: Color) {
        switch state {
        case .granted: (Color.csOk.opacity(0.2), Color.csOk)
        case .denied: (Color.csRed.opacity(0.18), Color.csRed)
        case .ask: (Color.csTile, Color.csLabel)
        }
    }

    @ViewBuilder private var action: some View {
        switch state {
        case .ask:
            OnbPrimaryButton(title: "Grant Access", action: grant)
        case .granted:
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                Text("Granted").font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Color.csOk)
        case .denied:
            HStack(spacing: 8) {
                Text("Denied").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.csRed)
                GlassButton("Open System Settings", action: openSettings)
            }
        }
    }
}

private struct ProgressDots: View {
    let current: OnboardingStep
    let action: (OnboardingStep) -> Void

    var body: some View {
        // 1pt stack spacing + 3pt per-dot padding keeps the visible 7pt rhythm while tripling the
        // click target of each tiny dot.
        HStack(spacing: 1) {
            ForEach(OnboardingStep.allCases) { step in
                let isCurrent = step == current
                let isDone = step.rawValue < current.rawValue
                Button {
                    action(step)
                } label: {
                    Circle()
                        .fill(isCurrent ? Color.csAccent : (isDone ? Color.csOk.opacity(0.65) : Color.csWell))
                        .frame(width: 7, height: 7)
                        .overlay {
                            if !isCurrent, !isDone {
                                Circle().strokeBorder(Color.csBorder)
                            }
                        }
                        .padding(3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerOnHover()
                .focusEffectDisabled()
            }
        }
    }
}

// MARK: - Buttons & segmented control

/// Monochrome accent button for secondary primaries (the permission rows' "Grant Access") — the
/// footer's Continue owns the surface's single `GlowButton`, so this one stays quiet.
private struct OnbPrimaryButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.csOnAccent)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.csAccent.opacity(hovering ? 0.92 : 1), in: .rect(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
    }
}

private struct OnbGhostButton: View {
    let title: String
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovering && !disabled ? Color.csTitle : Color.csLabel)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        // No pointer over a disabled Back — the hand promises a click that won't land.
        .pointerStyle(disabled ? .default : .link)
        .onHover { hovering = $0 }
    }
}

private struct OnbSegmented<Value: Hashable>: View {
    let options: [(String, Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.1) { label, value in
                let selected = value == selection
                Button {
                    selection = value
                } label: {
                    Text(label)
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        // White always — the violet fill needs it in both appearances.
                        .foregroundStyle(selected ? Color.white : Color.csLabel)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(
                            selected ? Color.csVoice : Color.clear, in: .rect(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointerOnHover()
                .focusEffectDisabled()
            }
        }
        .padding(2)
        .background(Color.csWell, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.csBorder))
    }
}

// MARK: - Widget preview

/// Hosts a fresh instance of the app's real widget renderer for the given style and drives it with a
/// demo `WidgetAnimationInput`. Uses the shared `WidgetAnimationHostView`; the component instances are
/// its own (never the ones `StatusWidgetController` mounts). Voice-reactive states get a synthetic
/// level so the preview animates.
struct OnboardingWidgetPreview: NSViewRepresentable {
    let style: WidgetStyle
    let state: WidgetVisualState

    static func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        let scale = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WidgetAnimationHostView {
        let host = WidgetAnimationHostView()
        context.coordinator.reconcile(style: style, state: state, host: host)
        return host
    }

    func updateNSView(_ host: WidgetAnimationHostView, context: Context) {
        context.coordinator.reconcile(style: style, state: state, host: host)
    }

    /// Park the live component when the preview is torn down so its repeating animation/display link
    /// stops (the components own their frame drivers; `.parked` releases them).
    static func dismantleNSView(_ host: WidgetAnimationHostView, coordinator: Coordinator) {
        coordinator.park()
    }

    @MainActor
    final class Coordinator {
        private var style: WidgetStyle?
        private var component: (any WidgetAnimationComponent)?
        private let started = CACurrentMediaTime()

        func park() { component?.update(.parked) }

        func reconcile(style: WidgetStyle, state: WidgetVisualState, host: WidgetAnimationHostView) {
            if style != self.style || component == nil {
                component?.update(.parked)  // stop the outgoing component's driver before swapping
                self.style = style
                let created = Self.makeComponent(style)
                component = created
                host.mount(created.contentView)
            }
            let provider: (() -> Float)? =
                state.isVoiceReactive
                ? { [started] in Coordinator.synthLevel(for: state, at: CACurrentMediaTime() - started) }
                : nil
            component?.update(WidgetAnimationInput(state: state, levelProvider: provider))
        }

        private static func makeComponent(_ style: WidgetStyle) -> any WidgetAnimationComponent {
            let frame = NSRect(origin: .zero, size: style.widgetSize)
            switch style {
            case .fluid: return FluidWidgetView(frame: frame)
            case .matrix: return MatrixDotView(frame: frame)
            case .voiceBars: return VoiceBarsWidgetView(frame: frame)
            case .voiceWave: return VoiceWaveWidgetView(frame: frame)
            case .ember: return EmberWidgetView(frame: frame)
            }
        }

        static func synthLevel(for state: WidgetVisualState, at t: Double) -> Float {
            let loudness = Float(min(1, max(0, 0.5 + 0.4 * abs(sin(t * 3.1)) + 0.1 * sin(t * 7.7))))
            return state == .speaking ? loudness : -40 + 28 * loudness
        }
    }
}

// MARK: - Palette

extension Color {
    /// The voice-spectrum violet, now shared app-wide as `csVoice` (GlassKit) — kept as a local
    /// alias so the onboarding step views read naturally.
    fileprivate static let onbVoice = Color.csVoice

    /// The "speaking" cyan, used for the engine-step privacy note's info glyph.
    @MainActor fileprivate static var onbSpeaking: Color { Color(nsColor: WidgetAnimationPalette.speaking.nsColor) }
}
