import Synchronization
import VikyEngineCore

final class MeetingPickupDetector: Sendable {
    private static let sampleRate = 16_000
    private static let framesPerSecond = 50
    private static let samplesPerFrame = sampleRate / framesPerSecond
    private static let window = 2 * framesPerSecond
    private static let strideFrames = framesPerSecond / 2
    private static let maximumDelay = 8
    private static let capacity = window + maximumDelay + strideFrames

    private struct Envelope {
        var levels: [Double] = []
        var end: Double?
        var energy = 0.0
        var count = 0

        mutating func append(_ packet: MeetingCapturePacket) {
            let samples = packet.chunk.samples
            var index = 0
            while index < samples.count {
                let stop = min(index + samplesPerFrame - count, samples.count)
                for sample in samples[index..<stop] {
                    energy += Double(sample) * Double(sample)
                }
                count += stop - index
                index = stop
                if count == samplesPerFrame {
                    levels.append((energy / Double(count)).squareRoot())
                    end = packet.captureStartSeconds + Double(index) / Double(sampleRate)
                    count = 0
                    energy = 0
                }
            }
            if levels.count > capacity { levels.removeFirst(levels.count - capacity) }
        }
    }

    private struct State {
        var mic = Envelope()
        var system = Envelope()
        var checkedAt: Double?
        var consecutive = 0
        var detected = false

        mutating func evaluate() {
            guard let m = mic.end, let s = system.end else { return }
            let now = min(m, s)
            if abs(m - s) > Double(strideFrames) / Double(framesPerSecond) {
                detected = false
                consecutive = 0
                return
            }
            if let checkedAt, now - checkedAt < Double(strideFrames) / Double(framesPerSecond) { return }
            let micEnd = mic.levels.count - Int(((m - now) * Double(framesPerSecond)).rounded())
            let systemEnd = system.levels.count - Int(((s - now) * Double(framesPerSecond)).rounded())
            guard micEnd >= window, systemEnd >= window + maximumDelay else { return }
            checkedAt = now
            let local = mic.levels[(micEnd - window)..<micEnd]
            let match = (1...maximumDelay).contains { delay in
                let end = systemEnd - delay
                let remote = system.levels[(end - window)..<end]
                return Self.matches(local, remote)
            }
            consecutive = match ? min(3, consecutive + 1) : 0
            if !match || consecutive == 3 { detected = match }
        }

        static func matches(_ x: ArraySlice<Double>, _ y: ArraySlice<Double>) -> Bool {
            guard y.contains(where: { $0 > 0.01 }) else { return false }
            let xMean = x.reduce(0, +) / Double(window)
            let yMean = y.reduce(0, +) / Double(window)
            var xy = 0.0
            var xx = 0.0
            var yy = 0.0
            for (a, b) in zip(x, y) {
                let dx = a - xMean
                let dy = b - yMean
                xy += dx * dy
                xx += dx * dx
                yy += dy * dy
            }
            return xy > 0.85 * (xx * yy).squareRoot() && xx > 0 && yy > 0
        }
    }

    private let state = Mutex(State())

    func reset() { state.withLock { $0 = State() } }

    var isLikelyPickingUpSpeakers: Bool { state.withLock { $0.detected } }

    func observe(_ packet: MeetingCapturePacket, source: MeetingAudioSource) {
        state.withLock { value in
            switch source {
            case .microphone: value.mic.append(packet)
            case .system: value.system.append(packet)
            }
            value.evaluate()
        }
    }
}
