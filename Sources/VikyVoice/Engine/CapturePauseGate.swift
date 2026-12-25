import CoreAudio
import Synchronization
import VikyEngineCore

final class CapturePauseGate: Sendable {
    private struct Pause {
        let began: UInt64
        var ended: UInt64?
    }

    private static let nanosecondsPerSample = UInt64(1_000_000_000 / TakeAudioFile.sampleRate)

    private let pauses = Mutex<[Pause]>([])
    private let hostTime: @Sendable () -> UInt64

    init(hostTime: @escaping @Sendable () -> UInt64 = { mach_absolute_time() }) {
        self.hostTime = hostTime
    }

    func setPaused(_ paused: Bool) {
        pauses.withLock { pauses in
            let isPaused = pauses.last.map { $0.ended == nil } ?? false
            guard paused != isPaused else { return }
            let now = AudioConvertHostTimeToNanos(hostTime())
            if paused {
                pauses.append(Pause(began: now))
            } else {
                pauses[pauses.count - 1].ended = now
            }
        }
    }

    func filter(_ chunk: AudioChunk, startingAt hostTime: UInt64) -> AudioChunk? {
        pauses.withLock { pauses in
            guard !pauses.isEmpty else { return chunk }
            guard hostTime > 0 else { return nil }
            let start = AudioConvertHostTimeToNanos(hostTime)
            pauses.removeAll { pause in pause.ended.map { $0 <= start } ?? false }
            let count = chunk.samples.count
            var kept: [Range<Int>] = []
            var next = 0
            for pause in pauses {
                let began = pause.began > start ? Int((pause.began - start) / Self.nanosecondsPerSample) : 0
                if next < min(began, count) { kept.append(next..<min(began, count)) }
                guard let ended = pause.ended else {
                    next = count
                    break
                }
                let resumed = (ended - start + Self.nanosecondsPerSample - 1) / Self.nanosecondsPerSample
                next = max(next, min(Int(resumed), count))
            }
            if next < count { kept.append(next..<count) }
            guard let first = kept.first else { return nil }
            guard first != 0..<count else { return chunk }
            return AudioChunk(
                samples: kept.flatMap { chunk.samples[$0] }, startSample: chunk.startSample + Int64(first.lowerBound))
        }
    }
}
