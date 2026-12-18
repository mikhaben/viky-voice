import AVFoundation
import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

struct LocalSTTIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIKY_LOCAL_STT_AUDIO"] != nil))
    func syntheticSpeechThroughAppFactory() async throws {
        let environment = ProcessInfo.processInfo.environment
        let path = try #require(environment["VIKY_LOCAL_STT_AUDIO"])
        let model = try #require(environment["VIKY_LOCAL_STT_MODEL"])
        let directory = URL(fileURLWithPath: try #require(environment["VIKY_LOCAL_STT_MODEL_DIRECTORY"]))
        TestDataRoot.activate()
        if let tokenizerBase = environment["VIKY_LOCAL_STT_TOKENIZER_BASE"] {
            let destination = AppDataLocations.whisperModelsDirectory
            if FileManager.default.fileExists(atPath: destination.path) == false {
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: tokenizerBase), to: destination)
            }
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        #expect(file.processingFormat.sampleRate == 16_000)
        #expect(file.processingFormat.channelCount == 1)
        let buffer = try #require(
            AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let config = DictationConfig(
            provider: .local, model: model,
            localModelDirectory: directory, localModelIsDownloaded: true,
            languageHint: .auto)
        let engine = try STTEngineFactory.make(config, apiKey: "")
        #expect(await engine.isAvailable())
        for pass in ["cold", "warm"] {
            let started = ContinuousClock.now
            var text = ""
            for try await result in engine.transcribe(.samples(samples, sampleRate: 16_000)) {
                if result.state == .final { text += result.text }
            }
            print("LOCAL_STT_RESULT pass=\(pass) model=\(model) elapsed=\(ContinuousClock.now - started) text=\(text)")
            let words = Set(text.lowercased().split { $0.isLetter == false }.map(String.init))
            #expect(words.isSuperset(of: ["fox", "dog", "cloud"]), "\(pass) pass transcribed: \(text)")
        }
    }
}
