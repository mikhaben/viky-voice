import AVFoundation
import Foundation
import VikyEngineAppleSupport

/// A take's history file that could not be encoded, verified, or moved into place.
enum TakeAudioFileError: LocalizedError, Equatable {
    /// The encoder produced something that won't open as audio, or opened with no frames.
    case emptyEncode

    var errorDescription: String? {
        "The recording was not written correctly."
    }
}

/// Turns the engine's retained 16 kHz mono samples into the history `.m4a` file.
enum TakeAudioFile {
    static let sampleRate: Double = 16_000

    static func duration(sampleCount: Int) -> TimeInterval {
        Double(sampleCount) / sampleRate
    }

    /// Creates the history directory and awaits the encode before the caller settles the take.
    ///
    /// The AAC is transcoded into a `-inprogress.m4a` sibling and only `moveItem`'d over `destination`
    /// once `AVAudioFile` has confirmed it opens *and* holds frames — so a torn write (the encoder
    /// throwing or dying mid-finalize) can never leave a corrupt file at the path every consumer reads
    /// from. The `transcode` seam exists so tests can force a failure without monkeypatching the vendor
    /// encoder. The temp name ends in `.m4a` so `AVAudioFile` infers the AAC container, and sits in
    /// `destination`'s directory so the final move is a single atomic rename on the same volume.
    @concurrent
    static func write(
        _ samples: [Float],
        to destination: URL,
        transcode: @Sendable (URL, URL) throws -> Void = { try AACEncoder.transcode(source: $0, to: $1) }
    ) async throws {
        let wav = FileManager.default.temporaryDirectory
            .appending(path: "\(UUID().uuidString)-take.wav")
        let inProgress = destination.deletingLastPathComponent()
            .appending(path: "\(UUID().uuidString)-inprogress.m4a")
        defer {
            try? FileManager.default.removeItem(at: wav)
            // After a successful move the temp is already gone; `try?` makes the second a no-op.
            try? FileManager.default.removeItem(at: inProgress)
        }
        try WAVCodec.wavData(from: samples, sampleRate: sampleRate).write(to: wav, options: .atomic)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try transcode(wav, inProgress)
        // `try?` so a file that won't even open counts as an empty/bad encode rather than re-surfacing
        // a raw CoreAudio error — the caller can't act on an AVAudioFile internals message anyway.
        guard let file = try? AVAudioFile(forReading: inProgress), file.length > 0 else {
            throw TakeAudioFileError.emptyEncode
        }
        try FileManager.default.moveItem(at: inProgress, to: destination)
    }
}
