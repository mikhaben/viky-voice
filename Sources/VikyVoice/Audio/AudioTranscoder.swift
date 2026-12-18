import AVFoundation

/// Mutable scratch state for the pull-based conversion loop below, boxed so it can be captured by
/// `AVAudioConverterInputBlock` (typed `@Sendable`). Safe as `@unchecked`: the converter's
/// documented contract calls the input block synchronously and only from the thread that calls
/// `convert(to:error:withInputFrom:)`, never concurrently and never after that call returns, so
/// nothing here is actually shared across threads.
private final class ConversionScratch: @unchecked Sendable {
    let inputBuffer: AVAudioPCMBuffer
    var reachedEndOfFile = false
    var framesRead: AVAudioFrameCount = 0
    var readError: Error?
    init(inputBuffer: AVAudioPCMBuffer) { self.inputBuffer = inputBuffer }
}

/// Shared pull-based `AVAudioConverter` pump behind the engine's WAV conversion and
/// `AACEncoder`'s AAC compression: one converter and one buffer pair for the whole file (a
/// converter rebuilt per chunk loses resampler filter state at chunk boundaries).
enum AudioTranscoder {
    /// Converts `source` into `destination` per `outputSettings`. `outputFormat` is the explicit
    /// PCM client format for the converter's target and the file writer's `commonFormat`/
    /// `interleaved` (WAV's case, where the PCM format can be spelled out directly); pass `nil` to
    /// let `AVAudioFile` derive it from `outputSettings` instead (AAC's case — compressed output
    /// has no PCM equivalent to hand it explicitly). `setupFailure`/`conversionFailure` are the
    /// caller's own error to throw for the two failure paths that aren't a more specific
    /// underlying I/O error, so each caller keeps its own error type and message. Blocking and
    /// `nonisolated` — callers stay responsible for already being off the main actor.
    nonisolated static func transcode(
        source: URL, destination: URL, outputFormat: AVAudioFormat?, outputSettings: [String: Any],
        setupFailure: Error, conversionFailure: Error
    ) throws {
        let inputFile = try AVAudioFile(forReading: source)
        // `AVAudioFile.read` raises an ObjC exception when asked for a read that starts at exact
        // end-of-file instead of reporting a zero-frame read, so the loop must stop pulling at
        // `totalFrames` on its own.
        let totalFrames = inputFile.length

        let outputFile: AVAudioFile
        let converterFormat: AVAudioFormat
        if let outputFormat {
            outputFile = try AVAudioFile(
                forWriting: destination, settings: outputSettings, commonFormat: outputFormat.commonFormat,
                interleaved: outputFormat.isInterleaved)
            converterFormat = outputFormat
        } else {
            outputFile = try AVAudioFile(forWriting: destination, settings: outputSettings)
            converterFormat = outputFile.processingFormat
        }

        guard
            let converter = AVAudioConverter(from: inputFile.processingFormat, to: converterFormat),
            let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFile.processingFormat, frameCapacity: 4096),
            let outputBuffer = AVAudioPCMBuffer(pcmFormat: converterFormat, frameCapacity: 4096)
        else {
            throw setupFailure
        }

        let scratch = ConversionScratch(inputBuffer: inputBuffer)
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if scratch.reachedEndOfFile {
                outStatus.pointee = .endOfStream
                return nil
            }
            if scratch.framesRead >= totalFrames {
                scratch.reachedEndOfFile = true
                outStatus.pointee = .endOfStream
                return nil
            }
            do {
                scratch.inputBuffer.frameLength = 0
                try inputFile.read(into: scratch.inputBuffer)
                guard scratch.inputBuffer.frameLength > 0 else {
                    scratch.reachedEndOfFile = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                scratch.framesRead += scratch.inputBuffer.frameLength
                outStatus.pointee = .haveData
                return scratch.inputBuffer
            } catch {
                // Mid-file failures stay fatal; only the exact-EOF read is guarded above.
                scratch.readError = error
                outStatus.pointee = .endOfStream
                return nil
            }
        }

        while true {
            outputBuffer.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError, withInputFrom: inputBlock)
            if let readError = scratch.readError { throw readError }
            switch status {
            case .haveData:
                try outputFile.write(from: outputBuffer)
            case .inputRanDry:
                continue
            case .endOfStream:
                return
            case .error:
                throw conversionError ?? conversionFailure
            @unknown default:
                throw conversionFailure
            }
        }
    }
}
