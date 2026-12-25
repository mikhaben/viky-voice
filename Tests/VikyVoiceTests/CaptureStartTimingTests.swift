import Testing

@testable import VikyVoice

@Suite("Capture start timing")
struct CaptureStartTimingTests {
    @Test("invalid meter values cannot signal microphone readiness")
    func invalidMeter() {
        for value in [Float.nan, .infinity, -.infinity, -1] {
            #expect(CaptureHearing(rms: value) != .sound)
        }
    }

    @Test("a microphone that opens silent reports its first buffer and its first sound once each")
    func silentOpening() {
        let press = ContinuousClock.now
        var timing = CaptureStartTiming(pressedAt: press)
        timing.requestMic(at: press + .milliseconds(12))
        timing.openMic(at: press + .milliseconds(240))

        let lines = [
            timing.hear(.digitalSilence, levelDB: -140, at: press + .milliseconds(350)),
            timing.hear(.digitalSilence, levelDB: -140, at: press + .milliseconds(450)),
            timing.hear(.sound, levelDB: -31.6, at: press + .milliseconds(1_450)),
            timing.hear(.sound, levelDB: -20, at: press + .milliseconds(1_550)),
        ]

        #expect(
            lines == [
                "capture.firstAudio micRequestedMs=12 micOpenMs=240 firstAudioMs=350 silent=true levelDBFS=-140",
                nil, "capture.firstSignal firstSignalMs=1450 levelDBFS=-32", nil,
            ])
    }

    @Test("a microphone that opens with sound needs one line")
    func liveOpening() {
        let press = ContinuousClock.now
        var timing = CaptureStartTiming(pressedAt: press)
        timing.requestMic(at: press + .milliseconds(5))
        timing.openMic(at: press + .milliseconds(80))
        #expect(
            timing.hear(.sound, levelDB: -20, at: press + .milliseconds(180))
                == "capture.firstAudio micRequestedMs=5 micOpenMs=80 firstAudioMs=180 silent=false levelDBFS=-20")
        #expect(timing.hear(.sound, levelDB: -20, at: press + .milliseconds(280)) == nil)
    }
}
