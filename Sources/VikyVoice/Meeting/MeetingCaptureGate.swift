import Foundation
import Synchronization
import VikyEngineAppleMeeting
import VikyEngineCore

final class MeetingCaptureGate: Sendable {
    private struct Interval {
        let start: Double
        var end: Double?

        func overlaps(_ packet: MeetingCapturePacket) -> Bool {
            start < packet.captureEndSeconds && (end ?? .infinity) > packet.captureStartSeconds
        }

        func frames(in packet: MeetingCapturePacket) -> Range<Int> {
            let count = Double(packet.chunk.samples.count)
            let first = ((start - packet.captureStartSeconds) * 16_000).rounded(.down)
            let last = end.map { (($0 - packet.captureStartSeconds) * 16_000).rounded(.up) } ?? count
            let lower = Int(min(count, max(0, first)))
            let upper = Int(min(count, max(Double(lower), last)))
            return lower..<upper
        }

        func duration(before time: Double) -> Double {
            max(0, min(time, end ?? time) - start)
        }
    }

    private struct State {
        var pauses: [Interval] = []
        var mutes: [Interval] = []
        var lastToggle: Double?
        var unmutedMicrophoneFrames = false
        var discarded = false
    }

    private let state = Mutex(State())
    private let pickup = MeetingPickupDetector()

    var possibleSpeakerPickup: Bool { pickup.isLikelyPickingUpSpeakers }

    var microphoneWasExcluded: Bool {
        state.withLock { !$0.mutes.isEmpty && !$0.unmutedMicrophoneFrames }
    }

    func setPaused(_ paused: Bool, at time: Double = ProcessInfo.processInfo.systemUptime) {
        state.withLock {
            Self.set(paused, in: &$0.pauses, at: time)
            $0.lastToggle = time
            pickup.reset()
        }
    }

    func setMuted(_ muted: Bool, at time: Double = ProcessInfo.processInfo.systemUptime) {
        state.withLock {
            Self.set(muted, in: &$0.mutes, at: time)
            $0.lastToggle = time
            pickup.reset()
        }
    }

    func discard() {
        state.withLock {
            $0.discarded = true
            pickup.reset()
        }
    }

    func pausedDuration(at time: Double) -> Double {
        state.withLock { $0.pauses.reduce(0) { $0 + $1.duration(before: time) } }
    }

    private static func set(_ enabled: Bool, in intervals: inout [Interval], at time: Double) {
        let isEnabled = intervals.last.map { $0.end == nil } ?? false
        guard enabled != isEnabled else { return }
        if enabled {
            intervals.append(Interval(start: time))
        } else {
            intervals[intervals.count - 1].end = time
        }
    }

    func filter(
        _ packet: MeetingCapturePacket, source: MeetingAudioSource, converted: Bool = false
    ) -> MeetingCapturePacket? {
        state.withLock { state in
            guard !state.discarded, !converted || packet.captureStartSeconds > 0 else { return nil }
            let all = 0..<packet.chunk.samples.count
            let pauses = state.pauses.map { $0.frames(in: packet) }.filter { !$0.isEmpty }
            let kept = Self.excluding(pauses, from: all)
            guard let first = kept.first else { return nil }
            let mutes = source == .microphone ? state.mutes.map { $0.frames(in: packet) }.filter { !$0.isEmpty } : []
            let maskBoundary =
                converted
                && (!pauses.isEmpty || !mutes.isEmpty || state.pauses.contains { $0.overlaps(packet) }
                    || (source == .microphone && state.mutes.contains { $0.overlaps(packet) }))
            if source == .microphone, !maskBoundary, kept.contains(where: { !Self.excluding(mutes, from: $0).isEmpty })
            {
                state.unmutedMicrophoneFrames = true
            }

            if first == all, mutes.isEmpty, !maskBoundary,
                state.pauses.last.map({ $0.end != nil }) ?? true,
                state.mutes.last.map({ $0.end != nil }) ?? true,
                packet.captureStartSeconds >= (state.lastToggle ?? -.infinity)
            {
                pickup.observe(packet, source: source)
            }

            var samples = packet.chunk.samples
            if maskBoundary {
                samples = Array(repeating: 0, count: kept.reduce(0) { $0 + $1.count })
            } else {
                for muted in mutes {
                    for frame in muted { samples[frame] = 0 }
                }
                if first != all { samples = kept.flatMap { samples[$0] } }
            }
            let inputStart = packet.captureStartSeconds + Double(first.lowerBound) / 16_000
            let timeRemoved = state.pauses.reduce(0) { $0 + $1.duration(before: inputStart) }
            guard maskBoundary || timeRemoved > 0 || first != all || !mutes.isEmpty else { return packet }
            let start = inputStart - timeRemoved
            return MeetingCapturePacket(
                chunk: AudioChunk(samples: samples, startSample: packet.chunk.startSample + Int64(first.lowerBound)),
                captureStartSeconds: start, captureEndSeconds: start + Double(samples.count) / 16_000)
        }
    }

    private static func excluding(_ excluded: [Range<Int>], from frames: Range<Int>) -> [Range<Int>] {
        var next = frames.lowerBound
        var kept: [Range<Int>] = []
        for range in excluded {
            if range.upperBound <= next { continue }
            if range.lowerBound >= frames.upperBound { break }
            if range.lowerBound > next { kept.append(next..<range.lowerBound) }
            next = range.upperBound
        }
        if next < frames.upperBound { kept.append(next..<frames.upperBound) }
        return kept
    }
}

private final class MeetingInputIterator<Element: Sendable>: @unchecked Sendable {
    private var iterator: AsyncThrowingStream<Element, Error>.AsyncIterator

    init(_ stream: AsyncThrowingStream<Element, Error>) { iterator = stream.makeAsyncIterator() }

    func next() async throws -> Element? { try await iterator.next() }
}

struct ControlledMeetingSystemAudio: SystemAudioInput {
    let input: any SystemAudioInput
    let gate: MeetingCaptureGate

    func start() async throws -> AsyncThrowingStream<SystemAudioEvent, Error> {
        let iterator = MeetingInputIterator(try await input.start())
        return AsyncThrowingStream(unfolding: {
            while let event = try await iterator.next() {
                switch event {
                case .backend: return event
                case .packet(let packet):
                    if let filtered = gate.filter(packet, source: .system, converted: true) { return .packet(filtered) }
                }
            }
            return nil
        })
    }

    func stop() async { await input.stop() }
}

struct ControlledMeetingMicrophone: MeetingMicrophoneInput {
    let input: any MeetingMicrophoneInput
    let gate: MeetingCaptureGate

    func startMeetingCapture(device: AudioDeviceSelection) async throws -> AsyncThrowingStream<
        MeetingCapturePacket, Error
    > {
        let iterator = MeetingInputIterator(try await input.startMeetingCapture(device: device))
        return AsyncThrowingStream(unfolding: {
            while let packet = try await iterator.next() {
                if let filtered = gate.filter(packet, source: .microphone, converted: true) { return filtered }
            }
            return nil
        })
    }

    func stopMeetingCapture() async { await input.stopMeetingCapture() }
}
