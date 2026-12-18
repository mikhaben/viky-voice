import AVFoundation

/// Encodes audio into the app's small mono 16 kHz / 32 kbps AAC `.m4a` format.
///
/// AAC in an `.m4a` container needs no new dependency (`AVAudioFile`/`AVAudioConverter`, already used
/// by the engine's own resampling step) and keeps the history files an order of magnitude smaller
/// than the raw WAV scratch — 32 kbps here vs. the 1.5 Mbps the 16 kHz mono Float32 WAV costs.
enum AACEncoder {
    enum EncodeError: LocalizedError {
        case conversionFailed

        var errorDescription: String? { "Could not compress the audio." }
    }

    private static let sampleRate: Double = 16_000
    private static let bitRate = 32_000

    /// AAC has no PCM equivalent to spell out as an explicit output format, so this leans on
    /// `AudioTranscoder`'s `outputFormat: nil` path — the shared pump (also used by
    /// the engine's WAV conversion) derives the converter's target format from `AVAudioFile`
    /// itself. Writing through `AVAudioFile` with compressed `settings` transparently AAC-encodes
    /// each PCM buffer as it's written — no separate `AVAssetWriter` pipeline needed.
    static func transcode(source: URL, to destination: URL) throws {
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        try AudioTranscoder.transcode(
            source: source, destination: destination, outputFormat: nil, outputSettings: outputSettings,
            setupFailure: EncodeError.conversionFailed, conversionFailure: EncodeError.conversionFailed)
    }
}
