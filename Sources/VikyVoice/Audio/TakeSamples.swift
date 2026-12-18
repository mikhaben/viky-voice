import AVFoundation
import Foundation

/// Decodes a saved history file to the engine's 16 kHz mono Float32 sample contract.
enum TakeSamples {
    static let sampleRate: Double = 16_000

    @concurrent
    static func decode(fileURL: URL) async throws -> [Float] {
        let input = try AVAudioFile(forReading: fileURL)
        guard
            let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: false),
            let converter = AVAudioConverter(from: input.processingFormat, to: outputFormat),
            let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: input.processingFormat, frameCapacity: 4096),
            let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: outputFormat, frameCapacity: 4096)
        else {
            throw TakeSamplesError.conversionFailed
        }

        let scratch = TakeSamplesScratch(inputBuffer: inputBuffer, totalFrames: input.length)
        var samples: [Float] = []
        while !scratch.reachedEnd {
            outputBuffer.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(
                to: outputBuffer,
                error: &conversionError,
                withInputFrom: { _, inputStatus in
                    guard !scratch.reachedEnd else {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    guard scratch.framesRead < scratch.totalFrames else {
                        scratch.reachedEnd = true
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    scratch.inputBuffer.frameLength = 0
                    do {
                        try input.read(into: scratch.inputBuffer)
                    } catch {
                        inputStatus.pointee = .endOfStream
                        scratch.readError = error
                        scratch.reachedEnd = true
                        return nil
                    }
                    guard scratch.inputBuffer.frameLength > 0 else {
                        inputStatus.pointee = .endOfStream
                        scratch.reachedEnd = true
                        return nil
                    }
                    scratch.framesRead += AVAudioFramePosition(scratch.inputBuffer.frameLength)
                    inputStatus.pointee = .haveData
                    return scratch.inputBuffer
                })
            if let readError = scratch.readError { throw readError }
            if let conversionError { throw conversionError }
            if outputBuffer.frameLength > 0, let channel = outputBuffer.floatChannelData?[0] {
                samples.append(
                    contentsOf: UnsafeBufferPointer(
                        start: channel, count: Int(outputBuffer.frameLength)))
            }
            if status == .endOfStream || status == .error { scratch.reachedEnd = true }
            if status == .error { throw TakeSamplesError.conversionFailed }
        }
        return samples
    }
}

private final class TakeSamplesScratch: @unchecked Sendable {
    let inputBuffer: AVAudioPCMBuffer
    let totalFrames: AVAudioFramePosition
    var framesRead: AVAudioFramePosition = 0
    var reachedEnd = false
    var readError: Error?

    init(inputBuffer: AVAudioPCMBuffer, totalFrames: AVAudioFramePosition) {
        self.inputBuffer = inputBuffer
        self.totalFrames = totalFrames
    }
}

enum TakeSamplesError: LocalizedError {
    case conversionFailed

    var errorDescription: String? {
        switch self {
        case .conversionFailed:
            "Could not decode the saved recording for retranscription."
        }
    }
}
