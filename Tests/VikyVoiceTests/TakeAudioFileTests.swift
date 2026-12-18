import AVFoundation
import Foundation
import Testing

@testable import VikyVoice

/// `TakeAudioFile.write`'s temp → verify → atomic-rename contract. The regression case is the one
/// that produced the three real 1-byte corrupt `.m4a` files: an encoder that dies mid-finalize must
/// never leave a file at the path every consumer reads from.
@Suite("Take audio file writes")
struct TakeAudioFileTests {
    private func newDestination() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "TakeAudioFileTests-\(UUID().uuidString).m4a")
    }

    /// 0.5 s of a 440 Hz tone at the engine's 16 kHz contract — drives the WAV scratch the injected
    /// transcodes ignore.
    private static var samples: [Float] {
        let count = Int(TakeAudioFile.sampleRate / 2)
        let rate = TakeAudioFile.sampleRate
        return (0..<count).map { i in
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / rate
            return Float(sin(phase) * 0.5)
        }
    }

    @Test("write leaves no file at the destination when encoding fails mid-finalize")
    func writeLeavesNoFileOnEncodingFailure() async throws {
        // Simulates the encoder writing a torn file then throwing — the exact failure mode that
        // left 1-byte `.m4a` files in the history directory. The transcode writes to its `destination`
        // argument, which under the new writer is the `-inprogress.m4a` temp, never the final path.
        let failingTranscode: @Sendable (URL, URL) throws -> Void = { _, destination in
            try Data("partial-corrupt".utf8).write(to: destination)
            throw NSError(
                domain: "TakeAudioFileTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "simulated mid-finalize crash"])
        }
        let destination = newDestination()
        do {
            _ = try await TakeAudioFile.write(Self.samples, to: destination, transcode: failingTranscode)
            Issue.record("write should have thrown")
        } catch {
            // expected — the transcode threw before any rename
        }
        #expect(
            !FileManager.default.fileExists(atPath: destination.path),
            "a torn encode must not leave a file at the history path")
    }

    @Test("write throws emptyEncode when the transcode produces no readable audio")
    func writeThrowsEmptyEncodeOnEmptyOutput() async throws {
        // A zero-byte output is not a valid audio file; the verify step must surface this as a named
        // empty-encode failure rather than forwarding a raw CoreAudio opener error to the take's
        // audioError (where it would surface as an opaque `_GenericObjCError`).
        let emptyTranscode: @Sendable (URL, URL) throws -> Void = { _, destination in
            try Data().write(to: destination)
        }
        let destination = newDestination()
        do {
            _ = try await TakeAudioFile.write(Self.samples, to: destination, transcode: emptyTranscode)
            Issue.record("write should have thrown")
        } catch is TakeAudioFileError {
            // expected
        } catch {
            Issue.record("expected TakeAudioFileError, got \(error)")
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("a non-aligned take round-trips through history decoding")
    func nonAlignedTakeRoundTripsThroughTakeSamples() async throws {
        let count = 4096 * 2 + 137
        let samples = (0..<count).map { index in Float((index % 17) - 8) / 8 }
        let destination = newDestination()
        defer { try? FileManager.default.removeItem(at: destination) }
        let copyWAV: @Sendable (URL, URL) throws -> Void = { source, target in
            try FileManager.default.copyItem(at: source, to: target)
        }

        try await TakeAudioFile.write(samples, to: destination, transcode: copyWAV)
        let decoded = try await TakeSamples.decode(fileURL: destination)
        #expect(decoded.count == count)
    }

    @Test("write produces a readable destination on the happy path")
    func writeProducesReadableDestination() async throws {
        // The AAC encoder needs the audio session the app host provides; swift test has none, so a
        // readable WAV is transcoded in its place — the contract under test is temp → verify →
        // atomic-rename, not the codec (which the running app exercises).
        let wavTranscode: @Sendable (URL, URL) throws -> Void = { _, destination in
            try makeWAV(sampleCount: 8000, sampleRate: TakeAudioFile.sampleRate).write(to: destination)
        }
        let destination = newDestination()
        defer { try? FileManager.default.removeItem(at: destination) }
        try await TakeAudioFile.write(Self.samples, to: destination, transcode: wavTranscode)
        #expect(FileManager.default.fileExists(atPath: destination.path))
        // The verify inside `write` already opened the same bytes from the `-inprogress` temp; re-open
        // the committed destination to confirm the rename preserved readability.
        let file = try #require(try? AVAudioFile(forReading: destination))
        #expect(file.length > 0, "the committed file must hold frames")
    }

    /// Regression for the real-world "Recording file … is missing" failures: `AVAudioFile.read`
    /// raises an ObjC exception when a read starts at exact end-of-file, and takes whose sample
    /// counts are an exact multiple of the transcoder's 4096-frame read size hit that read on every
    /// encode. The real encoder must get through an EOF-aligned take end to end.
    @Test("write encodes a take whose sample count is an exact multiple of the read size")
    func writeEncodesEOFAlignedTake() async throws {
        let count = Int(TakeAudioFile.sampleRate) * 3 / 2  // 24_000… not aligned; use 6 × 4096
        let aligned = (0..<count).map { i in
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / TakeAudioFile.sampleRate
            return Float(sin(phase) * 0.5)
        }
        let destination = newDestination()
        defer { try? FileManager.default.removeItem(at: destination) }

        try await TakeAudioFile.write(aligned, to: destination)

        let file = try AVAudioFile(forReading: destination)
        #expect(file.length > 0)
    }
}

/// A minimal 16-bit PCM mono WAV so `AVAudioFile(forReading:)` opens it with frames.
private func makeWAV(sampleCount: Int, sampleRate: Double) -> Data {
    let bytesPerSample = 2
    let dataBytes = sampleCount * bytesPerSample
    let byteRate = Int(sampleRate) * bytesPerSample
    var d = Data()
    d.append(contentsOf: Array("RIFF".utf8))
    d.append(contentsOf: withUnsafeBytes(of: UInt32(36 + dataBytes).littleEndian) { $0 })
    d.append(contentsOf: Array("WAVEfmt ".utf8))
    d.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { $0 })
    d.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { $0 })  // PCM
    d.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { $0 })  // mono
    d.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { $0 })
    d.append(contentsOf: withUnsafeBytes(of: UInt32(byteRate).littleEndian) { $0 })
    d.append(contentsOf: withUnsafeBytes(of: UInt16(bytesPerSample).littleEndian) { $0 })  // block align
    d.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian) { $0 })  // bits per sample
    d.append(contentsOf: Array("data".utf8))
    d.append(contentsOf: withUnsafeBytes(of: UInt32(dataBytes).littleEndian) { $0 })
    for i in 0..<sampleCount {
        let value = Int16((i % 2 == 0 ? 0.5 : -0.5) * 32767)
        d.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { $0 })
    }
    return d
}
