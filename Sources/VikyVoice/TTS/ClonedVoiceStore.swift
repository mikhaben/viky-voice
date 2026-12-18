import FluidAudio
import Foundation
import Observation
import SwiftUI

/// A voice cloned from a reference recording. Only PocketTTS can use one — the other two on-device
/// engines ship fixed rosters — so these appear in the voice picker exactly when that backend is
/// selected.
struct ClonedVoice: Identifiable, Hashable, Sendable, Codable {
    /// Stable across renames: it names the `.bin` on disk.
    let id: UUID
    var name: String
    let createdAt: Date

    /// The `ttsVoice` value for this voice. Prefixed so it can never collide with a built-in voice
    /// id, and so `TTSCatalog.resolve` can tell the two apart without consulting the store.
    var voiceID: String { "\(ClonedVoiceStore.voiceIDPrefix)\(id.uuidString)" }

    var fileURL: URL { ClonedVoiceStore.directory.appending(path: "\(id.uuidString).bin") }
}

/// The cloned voices on disk, plus the clone operation itself. Voice conditioning is a small
/// (~500 KB) float blob per voice, so these live beside the app's own data rather than in the
/// FluidAudio model cache — deleting a model must not take the user's voices with it.
@MainActor
@Observable
final class ClonedVoiceStore {
    static var shared: ClonedVoiceStore { ModelStores.app.clonedVoices }

    /// The `ttsVoice` namespace for cloned voices. `TTSCatalog.resolve` treats any value starting
    /// with this as cloned and validates it against `voices` rather than a built-in roster.
    nonisolated static let voiceIDPrefix = "cloned:"

    /// PocketTTS conditions on 1–10 s of speech; anything longer is truncated by the cloner, and
    /// anything shorter is rejected outright. The recorder stops itself at the ceiling.
    nonisolated static let maxSampleDuration: Duration = .seconds(10)
    nonisolated static let minSampleSeconds: Double = 1.0

    private(set) var voices: [ClonedVoice] = []
    /// Non-nil while a clone is being computed — the encode is a CoreML forward pass, not instant.
    private(set) var isCloning = false
    private(set) var cloneError: String?

    nonisolated static var directory: URL {
        let dir = Store.appSupportDirectory.appending(path: "ClonedVoices")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let indexKey = "clonedVoices"
    private let cloner: PocketTTSCloner

    /// JSON-encoded `[ClonedVoice]`. Kept in sync with `voices` rather than read directly —
    /// `@AppStorage` inside an `@Observable` doesn't drive view updates on its own.
    @ObservationIgnored @AppStorage(ClonedVoiceStore.indexKey) private var indexData = Data()

    init(cloner: PocketTTSCloner) {
        self.cloner = cloner
        let decoded = (try? JSONDecoder().decode([ClonedVoice].self, from: indexData)) ?? []
        // Drop entries whose blob is gone (a hand-cleaned Application Support folder) so the picker
        // can't offer a voice that would fail at synthesis.
        voices = decoded.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
        if voices.count != decoded.count { persist() }
    }

    func voice(forID voiceID: String) -> ClonedVoice? {
        voices.first { $0.voiceID == voiceID }
    }

    /// The conditioning blob for a cloned `ttsVoice`, or `nil` if the id isn't one or its file is
    /// gone. Deliberately `nonisolated` and filesystem-only: both callers — `TTSCatalog.resolve`
    /// and the synthesis actor — sit outside the main actor, and neither should have to hop onto it
    /// just to answer "is this voice real?".
    nonisolated static func clonedVoiceURL(forID voiceID: String) -> URL? {
        guard voiceID.hasPrefix(voiceIDPrefix) else { return nil }
        let identifier = String(voiceID.dropFirst(voiceIDPrefix.count))
        guard UUID(uuidString: identifier) != nil else { return nil }
        let url = directory.appending(path: "\(identifier).bin")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Clones the voice in `sourceURL` and adds it under `name`. The source can be any audio file
    /// macOS can decode — FluidAudio converts to the 24 kHz mono the encoder wants — so both the
    /// file picker and a recording made through the app's own recorder feed the same path.
    func addVoice(named name: String, from sourceURL: URL) async {
        guard !isCloning else { return }
        isCloning = true
        cloneError = nil
        defer { isCloning = false }

        let id = UUID()
        let destination = Self.directory.appending(path: "\(id.uuidString).bin")
        do {
            try await cloner.cloneVoice(from: sourceURL, to: destination)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            voices.append(
                ClonedVoice(
                    id: id, name: trimmed.isEmpty ? Self.defaultName(index: voices.count + 1) : trimmed,
                    createdAt: Date()))
            persist()
        } catch {
            cloneError = error.localizedDescription
            try? FileManager.default.removeItem(at: destination)
        }
    }

    func rename(_ voice: ClonedVoice, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = voices.firstIndex(where: { $0.id == voice.id }) else { return }
        voices[index].name = trimmed
        persist()
    }

    func delete(_ voice: ClonedVoice) {
        try? FileManager.default.removeItem(at: voice.fileURL)
        voices.removeAll { $0.id == voice.id }
        persist()
    }

    private static func defaultName(index: Int) -> String { "Cloned Voice \(index)" }

    private func persist() {
        indexData = (try? JSONEncoder().encode(voices)) ?? Data()
    }
}
