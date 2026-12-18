import Testing
import VikyEngineCore

@testable import VikyVoice

struct MeetingPickupTests {
    private func signal(_ frame: Int) -> Float {
        Float(((frame * 37 + 47) * (frame + 57)) % 109) / 300
    }

    private func feed(
        _ detector: MeetingPickupDetector, frames: Int = 200, mic: (Int) -> Float
    ) {
        for frame in 0..<frames {
            for source: MeetingAudioSource in [.system, .microphone] {
                let value = source == .system ? signal(frame) : mic(frame)
                let packet = MeetingCapturePacket(
                    chunk: AudioChunk(samples: Array(repeating: value, count: 320), startSample: Int64(frame * 320)),
                    captureStartSeconds: Double(frame) / 50, captureEndSeconds: Double(frame + 1) / 50)
                detector.observe(packet, source: source)
            }
        }
    }

    @Test func pickupNeedsSustainedDelayedSpeech() {
        let detector = MeetingPickupDetector()
        feed(detector) { signal(max(0, $0 - 3)) / 3 }
        #expect(detector.isLikelyPickingUpSpeakers)
        detector.reset()
        #expect(!detector.isLikelyPickingUpSpeakers)
        feed(detector, frames: 125) { signal(max(0, $0 - 3)) / 3 }
        #expect(!detector.isLikelyPickingUpSpeakers)
    }

    @Test func concurrentVoicesAndQuietTracksDoNotTriggerPickup() {
        let detector = MeetingPickupDetector()
        feed(detector) { signal($0 + 26) }
        #expect(!detector.isLikelyPickingUpSpeakers)
        detector.reset()
        feed(detector) { _ in 0 }
        #expect(!detector.isLikelyPickingUpSpeakers)
    }
}
