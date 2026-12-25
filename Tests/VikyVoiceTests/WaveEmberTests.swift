import Testing

@testable import VikyVoice

@MainActor
struct WaveEmberTests {
    @Test("Voice Wave keeps moving in silence and responds to loud speech without flaring")
    func quietRecordingMoves() async throws {
        let stage = try await WidgetStage(style: .voiceWave)
        let silence = WidgetAnimationInput(state: .recording, levelProvider: { -140 })
        let speech = WidgetAnimationInput(state: .recording, levelProvider: { -8 })
        _ = try stage.play(silence, frames: 60, drawsAll: false)
        let quiet = try stage.play(silence, frames: 60)
        let spoken = try stage.play(speech, frames: 60)

        func height(_ picture: WidgetGlimpse) -> Int {
            let rows = picture.pixels.indices.filter { picture.pixels[$0].w > 64 }.map { $0 / picture.width }
            return (rows.last ?? 0) - (rows.first ?? 0) + 1
        }

        func medianHeight(_ pictures: ArraySlice<WidgetGlimpse>) -> Int {
            let heights = pictures.map(height).sorted()
            return heights[heights.count / 2]
        }

        let quietHeight = try #require(quiet.map(height).min())
        let expansion = medianHeight(spoken.suffix(30)) - medianHeight(quiet[...])
        let nearWhite = spoken.map { picture in
            picture.pixels.count { min($0.x, $0.y, $0.z) >= 210 }
        }
        let brightest = try #require(nearWhite.max())
        #expect(quietHeight >= 9, "quiet wave was only \(quietHeight) points tall")
        #expect((5...14).contains(expansion), "speech added \(expansion) points")
        #expect(brightest <= 8, "one voice frame had \(brightest) near-white pixels")
        let first = try #require(quiet.first)
        #expect(quiet.contains { $0.share(changedFrom: first) > 0.3 })
    }
}
