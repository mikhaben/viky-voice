import FluidAudio
import Foundation
import VikyEngineAppleTTS

/// The on-device speech engines behind `TTSProviderKind.local`. Selected through the Voice pane's
/// Model row — which `.local` previously had none of, there being only PocketTTS — so the persisted
/// `ttsModel` carries the raw value here and no new settings key is needed.
///
/// Ordered as the picker lists them: widest coverage first, then the English quality pick, then the
/// one you choose deliberately for cloning. All three run fully offline.
enum LocalTTSBackend: String, CaseIterable, Identifiable, Hashable, Sendable {
    case supertonic3, kokoro, pocketTts

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .supertonic3: "Supertonic-3"
        case .kokoro: "Kokoro 82M"
        case .pocketTts: "PocketTTS"
        }
    }

    /// Download size. Note the ordering against the language coverage: the widest-coverage model is
    /// also the smallest, which is why Supertonic is the default rather than a heavyweight upgrade.
    var sizeLabel: String {
        switch self {
        case .supertonic3: "~238 MB"
        case .kokoro: "~330 MB"
        case .pocketTts: "~549 MB"
        }
    }

    /// The one-line trade-off shown in the picker. Written so the choice is obvious without
    /// leaving the row — what it costs, what it covers, and the one thing only PocketTTS does.
    var note: String {
        switch self {
        case .supertonic3: "31 languages · 44.1 kHz · smallest download"
        case .kokoro: "9 languages · best-understood quality · English-first"
        case .pocketTts: "6 languages · clones a voice from a sample · largest"
        }
    }

    /// Only PocketTTS can condition synthesis on a reference recording; the other two ship fixed
    /// voice rosters. Drives whether the Voice pane offers the cloning block at all.
    var clonesVoices: Bool { self == .pocketTts }

    /// Sample rate of the audio this backend hands back, which the WAV wrapper needs and which
    /// differs per engine — Supertonic is the only one above 24 kHz.
    var sampleRate: Double {
        switch self {
        case .supertonic3: 44100
        case .kokoro, .pocketTts: 24000
        }
    }

    // MARK: - On-disk layout

    /// Everything lands under the app's own Application Support folder rather than FluidAudio's
    /// `~/.cache` default, so the bytes sit beside the speech models and one folder holds
    /// everything the app downloaded. See `AppDataLocations`.
    /// Test seam: when set, every path derived from `modelsBase` resolves here instead of
    /// `AppDataLocations.fluidAudioModelsDirectory`, so `isDownloaded()` can be exercised against a
    /// fixture tree without touching Application Support. Tests reset it in teardown.
    nonisolated(unsafe) static var fixtureModelsBase: URL?
    nonisolated static var modelsBase: URL { fixtureModelsBase ?? AppDataLocations.fluidAudioModelsDirectory }

    /// PocketTTS's downloader takes the *parent* of the models directory and appends
    /// `Models/<repo>` itself, where Kokoro's and Supertonic's take the models directory directly.
    /// This is the argument each one expects — do not pass `modelsBase` to PocketTTS.
    var downloadRoot: URL {
        switch self {
        case .pocketTts: AppDataLocations.fluidAudioRoot
        case .kokoro, .supertonic3: Self.modelsBase
        }
    }

    /// The directory the engine's own files land in. Every path component comes from FluidAudio's
    /// constants rather than a literal, so a republished repo layout can't leave this pointing at
    /// nothing — the same discipline the PocketTTS path has always used.
    var repoDirectory: URL {
        switch self {
        case .pocketTts:
            return Self.modelsBase.appending(path: Repo.pocketTts.folderName)
        case .kokoro:
            return Self.modelsBase.appending(path: Repo.kokoroAne.folderName)
        case .supertonic3:
            return Self.modelsBase.appending(path: Repo.supertonic3.folderName)
        }
    }

    /// Kokoro's English grapheme-to-phoneme bundle lands in FluidAudio's **shared** `~/.cache`
    /// tree, *not* beside the ANE models and not under this app's models directory at all — and
    /// English synthesis hard-fails without it. So it counts toward "downloaded" and has to be
    /// removed on delete; treating the ANE bundle alone as the whole install would promise offline
    /// speech that then reaches for the network on first use.
    ///
    /// Files rather than the directory, and derived from `KokoroModelCache` rather than rebuilt
    /// from `modelsBase`: the folder is shared with FluidAudio's other lexicon consumers, so only
    /// the files this app's download put there are removed. `g2pDirectory` is exactly where
    /// `isG2PInstalled()` looks, which is what keeps "downloaded" and "deleted" answering about
    /// the same bytes — the old `modelsBase`-derived path never existed, so delete reclaimed
    /// nothing while the UI reported the model gone.
    var supportFiles: [URL] {
        switch self {
        case .kokoro:
            guard let directory = KokoroModelCache.g2pDirectory else { return [] }
            return KokoroModelCache.requiredG2PFiles.sorted().map { directory.appending(path: $0) }
        case .supertonic3, .pocketTts: return []
        }
    }

    /// Present iff the engine's required files are all on disk. Defers to each engine's own model
    /// cache — the same check the loader and the provisioner agree on — so the gate can never
    /// disagree with what `PocketTTSProvisioner`/`KokoroProvisioner`/`Supertonic3Provisioner`
    /// actually lay down, and a preview or an MCP `speak` can never kick off a silent
    /// multi-hundred-MB fetch (every one of these engines downloads on demand inside its own
    /// `initialize()`).
    nonisolated func isDownloaded() -> Bool {
        switch self {
        case .pocketTts:
            // The engine owns the required-file set for the language pack, so defer to its own
            // check rather than re-deriving it (and risking drift from what `PocketTTSProvisioner`
            // actually lays down).
            PocketTTSModelCache.isInstalled(in: downloadRoot)
        case .kokoro:
            // ANE chain plus its separate English G2P bundle — Kokoro cannot speak a word without
            // the latter, so both must be present.
            KokoroModelCache.isInstalled(in: downloadRoot) && KokoroModelCache.isG2PInstalled()
        case .supertonic3:
            // `downloadVariant` is the int4 VectorEstimator build the provisioner installs — the
            // gate must check exactly those files, never the root FP16 set the old check used.
            Supertonic3ModelCache.isInstalled(in: downloadRoot)
        }
    }
}
