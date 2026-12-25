import AVFoundation
import os

protocol LevelCapture: Sendable {
    func requestAccess() async -> Bool
    func start(onFailure: @escaping @Sendable (String) -> Void) async throws -> String
    func stop() async
    var decibels: Float { get }
}

struct CaptureFailure: LocalizedError {
    let errorDescription: String?
}

final class MicrophoneLevel: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: SampleVoice.silence)

    var decibels: Float { value.withLock { $0 } }
    func clear() { value.withLock { $0 = SampleVoice.silence } }

    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        let samples = UnsafeBufferPointer(start: channels[0], count: count * buffer.stride)
        var power: Float = 0
        for index in stride(from: 0, to: samples.count, by: buffer.stride) { power += samples[index] * samples[index] }
        let level = 20 * log10(max((power / Float(count)).squareRoot(), 1e-7))
        value.withLock { $0 = max(SampleVoice.silence, level) }
    }
}

actor MicrophoneCapture: LevelCapture {
    private static let productionTapFrames: AVAudioFrameCount = 4096

    nonisolated private let level = MicrophoneLevel()
    private var engine: AVAudioEngine?
    private var changes: Task<Void, Never>?

    nonisolated var decibels: Float { level.decibels }

    nonisolated func requestAccess() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    func start(onFailure: @escaping @Sendable (String) -> Void) throws -> String {
        stop()
        let engine = AVAudioEngine()
        try open(engine)
        self.engine = engine
        let configurationChanges = NotificationCenter.default
            .notifications(named: .AVAudioEngineConfigurationChange).map { _ in }
        changes = Task { [weak self] in
            for await _ in configurationChanges {
                guard let self, !Task.isCancelled else { return }
                do {
                    try await reopen()
                } catch {
                    await stop()
                    onFailure(error.localizedDescription)
                }
            }
        }
        return "System Default"
    }

    func stop() {
        changes?.cancel()
        changes = nil
        if let engine { close(engine) }
        engine = nil
        level.clear()
    }

    private func reopen() throws {
        guard let engine else { return }
        close(engine)
        try open(engine)
    }

    private func close(_ engine: AVAudioEngine) {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func open(_ engine: AVAudioEngine) throws {
        let format = engine.inputNode.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureFailure(errorDescription: EngineFailureMessages.noInputDeviceMessage)
        }
        let level = level
        engine.inputNode.installTap(onBus: 0, bufferSize: Self.productionTapFrames, format: nil) {
            @Sendable buffer, _ in level.measure(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch {
            close(engine)
            throw error
        }
    }
}
