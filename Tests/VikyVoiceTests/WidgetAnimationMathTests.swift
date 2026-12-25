import AppKit
import Testing

@testable import VikyVoice

@Suite("Widget levels, styles and presentation")
struct WidgetAnimationMathTests {
    @Test("dBFS normalization clamps the recorder range")
    func normalizedLevelBounds() {
        #expect(AudioLevelMath.normalizeLevel(-160) == 0)
        #expect(AudioLevelMath.normalizeLevel(AudioLevelMath.floorDB) == 0)
        #expect(AudioLevelMath.normalizeLevel(AudioLevelMath.ceilingDB) == 1)
        #expect(AudioLevelMath.normalizeLevel(0) == 1)
        #expect(AudioLevelMath.normalizeLevel(.nan) == 0)
    }

    @Test("the follower attacks faster than it releases")
    func attackAndRelease() {
        func follow(from current: Float, to target: Float) -> Float {
            AudioLevelMath.follow(current: current, target: target, deltaTime: 0.05, attack: 0.05, release: 0.22)
        }
        let attack = follow(from: 0, to: 1)
        let released = follow(from: 1, to: 0)

        #expect(attack > 0.6)
        #expect(released > 0.75)
        #expect(attack > 1 - released)
    }

    @Test("five styles keep their saved names and the approved capsule sizes")
    func styleGeometry() {
        #expect(WidgetStyle.allCases.map(\.rawValue) == ["pulse", "matrix", "verticalEqualizer", "equalizer", "ember"])
        #expect(WidgetStyle.allCases.map(\.widgetSize.width) == [40, 66, 76, 82, 40])
        #expect(WidgetStyle.allCases.allSatisfy { $0.widgetSize.height == 40 })
        #expect(WidgetStyle.matrix.cornerRadius == WidgetStyle.matrix.widgetSize.height / 2)
    }

    @MainActor
    @Test("all widget components accept one shared update payload")
    func unifiedComponentContract() {
        let components: [any WidgetAnimationComponent] = [
            FluidWidgetView(frame: .zero),
            MatrixDotView(frame: .zero),
            VoiceBarsWidgetView(frame: .zero),
            VoiceWaveWidgetView(frame: .zero),
            EmberWidgetView(frame: .zero),
        ]

        #expect(components.count == WidgetStyle.allCases.count)
        for component in components {
            component.update(.parked)
            component.update(WidgetAnimationInput(state: .processing))
        }

        let reactive = WidgetAnimationInput(state: .recording, levelProvider: { -12 })
        #expect(reactive.isVoiceReactive)
        #expect(WidgetAnimationInput(state: .listening, levelProvider: { -12 }).isVoiceReactive)
        #expect(!WidgetAnimationInput(state: .idle, levelProvider: { -12 }).isVoiceReactive)
    }

    @MainActor
    @Test("busy work, pause, and microphone errors have deterministic precedence")
    func appPresentationPrecedence() {
        #expect(
            AppState.resolvePresentationState(
                status: .transforming, isPaused: true, isListening: false,
                microphoneState: .ready, processingStalled: false) == .processing)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: true, isListening: false,
                microphoneState: .unavailable("busy"), processingStalled: false) == .paused)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: false, isListening: false,
                microphoneState: .starting, processingStalled: false) == .starting)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: false, isListening: false,
                microphoneState: .unavailable("busy"), processingStalled: false) == .microphoneUnavailable)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: false, isListening: true,
                microphoneState: .ready, processingStalled: false) == .listening)
        #expect(
            AppState.resolvePresentationState(
                status: .transcribing, isPaused: false, isListening: false,
                microphoneState: .ready, processingStalled: true) == .processingStalled)
    }

    @MainActor
    @Test("speaking precedence: recording and the stall warning outrank agent speech")
    func speakingWidgetPrecedence() {
        // The 2 s click-cancel transient wins over everything.
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .idle, isSpeaking: true, showingStopTransient: true) == .cancelled)
        // Live recording (red) and the stall warning (orange) both outrank speaking.
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .recording, isSpeaking: true, showingStopTransient: false) == .recording)
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .processingStalled, isSpeaking: true, showingStopTransient: false) == .processingStalled)
        // Speaking wins over processing / starting / idle / listening / paused / mic-unavailable.
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .processing, isSpeaking: true, showingStopTransient: false) == .speaking)
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .idle, isSpeaking: true, showingStopTransient: false) == .speaking)
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .listening, isSpeaking: true, showingStopTransient: false) == .speaking)
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .paused, isSpeaking: true, showingStopTransient: false) == .speaking)
        // With nothing speaking, the pipeline maps straight through unchanged.
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .idle, isSpeaking: false, showingStopTransient: false) == .idle)
        #expect(
            StatusWidgetController.resolveWidgetVisualState(
                pipeline: .recording, isSpeaking: false, showingStopTransient: false) == .recording)
    }

    @MainActor
    @Test("the speaking state is voice-reactive in a distinct cyan palette")
    func speakingVoiceReactivity() {
        #expect(WidgetAnimationInput(state: .speaking, levelProvider: { 0.5 }).isVoiceReactive)
        #expect(WidgetAnimationInput(state: .speaking).isVoiceReactive == false)

        // Cyan/blue family: blue dominates and is clearly above red — distinct from the violet
        // recording accent, the green processing accent, and the red/amber status colors.
        let speaking = WidgetAnimationPalette.speaking
        #expect(speaking.blue > speaking.red)
        #expect(speaking.green > speaking.red)
        #expect(speaking.blue > 0.9)

        // Recording keeps far more red than speaking, so the two live-audio states can't blur.
        #expect(WidgetAnimationPalette.recording.red > speaking.red + 0.3)
        #expect(WidgetAnimationPalette.color(for: .speaking) == speaking)
    }

    @Test("transformation prompt forbids conversational replies")
    func transformationSystemContract() {
        let prompt = TransformationContract.systemPrompt(userInstructions: "proofread and format")
        #expect(prompt.contains("proofread and format"))
        #expect(prompt.contains("Return only the final transformed text"))
        #expect(prompt.contains("Do not address the user"))
        #expect(prompt.contains("return it unchanged"))
    }

    @Test("finalText trims output and falls back to the transcript only when empty")
    func transformationFinalText() {
        // A legitimate expand-style transformation is delivered verbatim (no deflection heuristic).
        let expanded = """
            Thanks for the update. Could you please share the source file so I can proofread it?
            """
        #expect(TransformationContract.finalText(output: expanded, transcript: "send it") == expanded)
        // Empty output falls back to the raw transcript rather than pasting nothing.
        #expect(TransformationContract.finalText(output: "   \n ", transcript: "keep me") == "keep me")
        // Surrounding whitespace is trimmed.
        #expect(
            TransformationContract.finalText(
                output: "  Okay, this is fixed.  ", transcript: "x") == "Okay, this is fixed.")
    }
}
