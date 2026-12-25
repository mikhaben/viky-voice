import Testing
import VikyEngineCore

@testable import VikyVoice

struct MeetingCaptureGateTests {
    @Test func nativeCoverageCanExtendPastOutputFrames() throws {
        let gate = MeetingCaptureGate()
        gate.setPaused(true, at: 100.125)
        let audio = MeetingCapturePacket(
            chunk: AudioChunk(samples: Array(repeating: 1, count: 1_999), startSample: 0),
            captureStartSeconds: 100, captureEndSeconds: 100.126)
        let packet = try #require(gate.filter(audio, source: .system, converted: true))
        #expect(packet.chunk.samples.allSatisfy { $0 == 0 })
    }

    @Test func convertedPacketAcrossResumeKeepsTimingButNoFilterTail() throws {
        let gate = MeetingCaptureGate()
        gate.setPaused(true, at: 100)
        gate.setPaused(false, at: 100.125)
        let audio = MeetingCapturePacket(
            chunk: AudioChunk(samples: Array(repeating: 1, count: 4_000), startSample: 0),
            captureStartSeconds: 100, captureEndSeconds: 100.25)
        let packet = try #require(gate.filter(audio, source: .system, converted: true))
        #expect(packet.captureStartSeconds == 100)
        #expect(packet.chunk.samples == Array(repeating: 0, count: 2_000))
        let later = MeetingCapturePacket(chunk: audio.chunk, captureStartSeconds: 100.25, captureEndSeconds: 100.5)
        #expect(gate.filter(later, source: .system, converted: true)?.chunk.samples == audio.chunk.samples)
    }

    @Test("a closed lid warns once per closing, and not while the microphone isn't needed")
    func cutOffMicrophoneWarning() {
        var warning = CutOffMicrophoneWarning()
        func isDue(needed: Bool = true, cutOff: Bool) -> Bool {
            warning.isDue(needsMicrophone: needed, isCutOff: { cutOff })
        }
        #expect(!isDue(cutOff: false))
        #expect(!isDue(needed: false, cutOff: true))
        #expect(isDue(cutOff: true))
        #expect(!isDue(needed: false, cutOff: true))
        #expect(!isDue(cutOff: true))
        #expect(!isDue(cutOff: false))
        #expect(isDue(cutOff: true))
    }

    @Test func fullyMutedMicrophoneDoesNotPresentAsMissing() {
        var controls = MeetingRecordingControls()
        controls.toggleMute()
        let result = MeetingResult(
            state: .completed, durationSeconds: 12, segments: [],
            laneOutcomes: [.system: .captured, .microphone: .empty])
        #expect(controls.settled(result).laneOutcomes[.microphone] == .off)
    }

    @Test
    func queuedPacketCrossingPauseAndMuteKeepsOneTimeline() throws {
        let gate = MeetingCaptureGate()
        gate.setPaused(true, at: 100.125)
        gate.setMuted(true, at: 100.25)
        gate.setPaused(false, at: 100.375)
        gate.setMuted(false, at: 100.5)

        let source = MeetingCapturePacket(
            chunk: AudioChunk(samples: Array(repeating: 1, count: 16_000), startSample: 0),
            captureStartSeconds: 100, captureEndSeconds: 101)
        let system = try #require(gate.filter(source, source: .system))
        let microphone = try #require(gate.filter(source, source: .microphone))
        #expect(system.captureStartSeconds == 100)
        #expect(system.captureEndSeconds == 100.75)
        #expect(microphone.captureStartSeconds == system.captureStartSeconds)
        #expect(microphone.captureEndSeconds == system.captureEndSeconds)
        #expect(system.chunk.samples == Array(repeating: 1, count: 12_000))
        #expect(
            microphone.chunk.samples
                == Array(repeating: 1, count: 2_000) + Array(repeating: 0, count: 2_000)
                + Array(repeating: 1, count: 8_000))

        let next = MeetingCapturePacket(
            chunk: AudioChunk(samples: [0.5], startSample: 0),
            captureStartSeconds: 101, captureEndSeconds: 101 + 1.0 / 16_000)
        #expect(gate.filter(next, source: .system)?.captureStartSeconds == system.captureEndSeconds)
        #expect(gate.filter(next, source: .microphone)?.captureStartSeconds == microphone.captureEndSeconds)
    }

    @Test
    func openPauseKeepsEarlierFramesAndRejectsLateAudio() throws {
        let gate = MeetingCaptureGate()
        gate.setPaused(true, at: 100.25)
        let boundary = MeetingCapturePacket(
            chunk: AudioChunk(samples: Array(repeating: 0.5, count: 8_000), startSample: 0),
            captureStartSeconds: 100, captureEndSeconds: 100.5)
        let paused = MeetingCapturePacket(
            chunk: AudioChunk(samples: [0.9], startSample: 0),
            captureStartSeconds: 100.5, captureEndSeconds: 100.5 + 1.0 / 16_000)

        for source in MeetingAudioSource.allCases {
            let prefix = try #require(gate.filter(boundary, source: source))
            #expect(prefix.chunk.samples == Array(repeating: 0.5, count: 4_000))
            #expect(prefix.captureEndSeconds == 100.25)
            #expect(gate.filter(paused, source: source) == nil)
        }
    }
}
