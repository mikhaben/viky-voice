import AppKit
import Testing

@testable import VikyVoice

let swiftMainFirstTintFraction = 0.006973185275648127

@MainActor
@Suite("First picture of a new take")
struct WidgetFirstPictureTests {
    private let recording = WidgetAnimationInput(state: .recording, levelProvider: { -20 })

    private func violetLean(_ picture: WidgetGlimpse) throws -> Double {
        let color = try #require(picture.color)
        return color.blue - color.green
    }

    @Test("Fluid paints the first recording tint from Swift main throughout idle motion")
    func firstRecordingPictureMatchesSwiftMain() async throws {
        let stage = try await WidgetStage(style: .fluid)
        let reference = try await WidgetStage(style: .fluid)
        let idle = WidgetAnimationInput(state: .idle)
        let target = WidgetAnimationPalette.recording
        let expectedTint = WidgetAnimationPalette.idle.mixed(toward: target, fraction: swiftMainFirstTintFraction)
        for take in 0..<60 {
            for scene in [stage, reference] {
                _ = try scene.play(recording, frames: 30 + take % 7, drawsAll: false)
                _ = try scene.play(idle, frames: 30, drawsAll: false)
                try #require(scene.tint == WidgetAnimationPalette.idle)
            }
            let actual = try #require(stage.play(recording, frames: 1).last)
            let expected = try #require(reference.play(recording, frames: 1, painting: expectedTint).last)
            #expect(actual.distance(to: expected) == 0, "first picture differed on take \(take)")
        }
    }

    @Test("Fluid paints the turn back to violet in the first picture of an interrupted fade", arguments: 4...12)
    func interruptedFadePaintsTheTurn(fadedFrames: Int) async throws {
        func firstPicture(painting choose: (StateColor) -> StateColor?) async throws -> Double {
            let stage = try await WidgetStage(style: .fluid)
            _ = try stage.play(recording, frames: 60, drawsAll: false)
            _ = try stage.play(WidgetAnimationInput(state: .idle), frames: fadedFrames, drawsAll: false)
            return try violetLean(
                #require(stage.play(recording, frames: 1, painting: choose(stage.tint)).last))
        }
        let held = try await firstPicture { $0 }
        let shown = try await firstPicture { _ in nil }
        let expected = try await firstPicture {
            $0.mixed(toward: WidgetAnimationPalette.recording, fraction: swiftMainFirstTintFraction)
        }
        let arrived = try await firstPicture { _ in WidgetAnimationPalette.recording }
        let trace = "after \(fadedFrames) faded frames violet leaned \(held) held, \(shown) shown, \(arrived) arrived"
        #expect(shown == expected, Comment(rawValue: trace))
        #expect(shown > held && shown < arrived, Comment(rawValue: trace))
    }

    @Test("a take started while the last color fades turns back in its first step", arguments: WidgetStyle.allCases)
    func interruptedFadeTurnsBack(style: WidgetStyle) async throws {
        let panel = ScreenedPanel(size: style.widgetSize)
        let view = style.makeView()
        view.reduceMotion(false)
        defer { panel.close() }
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        let goal = WidgetAnimationPalette.color(for: .recording, style: style)
        view.update(recording, carryingTint: goal)
        view.update(WidgetAnimationInput(state: .idle))
        let whole = goal.distance(to: WidgetAnimationPalette.idle)
        #expect(await view.comesTo { view.currentTint.distance(to: goal) > 0.2 * whole })
        let faded = view.currentTint
        #expect(faded.distance(to: goal) < whole)

        view.update(recording)
        #expect(view.currentTint == faded.mixed(toward: goal, fraction: swiftMainFirstTintFraction))
    }

    @Test("a picture still rendering when the state changes is never shown", arguments: WidgetStyle.allCases)
    func earlierPicturesAreNotPublished(style: WidgetStyle) async throws {
        let panel = ScreenedPanel(size: style.widgetSize)
        let view = style.makeView()
        view.reduceMotion(false)
        defer { panel.close() }
        await view.preparation?.value
        let layer = try #require(view.layer?.sublayers?.first)
        let witness = FirstPictureWitness(watching: view)
        let observation = layer.observe(\.contents) { _, _ in
            MainActor.assumeIsolated { witness.look() }
        }
        defer { observation.invalidate() }

        panel.contentView?.addSubview(view)
        let goal = WidgetAnimationPalette.color(for: .recording, style: style)
        view.update(recording, carryingTint: goal)
        #expect(await view.comesTo { witness.first != nil })

        let first = try #require(witness.first?.color?.nsColor)
        #expect(first.saturationComponent > 0.25, "\(style) first published \(first)")
    }
}

@MainActor
private final class FirstPictureWitness {
    private let view: WidgetMotionView
    private(set) var first: WidgetGlimpse?

    init(watching view: WidgetMotionView) { self.view = view }

    func look() {
        if first == nil, view.picture != nil { first = view.glimpse() }
    }
}
