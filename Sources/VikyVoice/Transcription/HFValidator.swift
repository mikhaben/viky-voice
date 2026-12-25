import Foundation

/// Read-only validation of a Hugging Face model repo against the public REST API (no auth — only
/// public repos are reachable, matching what `WhisperKit.download` itself can fetch
/// unauthenticated) — confirms the repo is reachable and not gated, then that the chosen variant
/// folder carries the three artifacts `WhisperKit.loadModels` requires.
enum HFValidator {
    /// A validated, ready-to-add model. `tokenizerNote` is set when the variant folder has no
    /// `tokenizer.json` — WhisperKit falls back to the stock `openai/whisper-{size}` tokenizer in
    /// that case, which is usually fine but worth surfacing once at validation time.
    struct ValidatedModel {
        let repoID: String
        let variant: String
        let displayName: String
        let sizeLabel: String
        let tokenizerNote: String?
    }

    /// Either a fully validated model, or — when the link didn't pin a specific variant folder —
    /// the repo root's subdirectories for the caller to offer as a picker.
    enum Outcome {
        case validated(ValidatedModel)
        case chooseVariant(repoID: String, candidates: [String])
    }

    private static let requiredArtifacts = ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]

    /// The bound on `Link: rel="next"` following. A WhisperKit variant folder is a few dozen
    /// entries and a whole repo a few hundred, so twenty pages is far past any real repo — it is
    /// there so a server that always advertises a next page cannot spin this loop forever.
    private static let maxTreePages = 20

    /// One HTTP call: body plus response headers. Production routes through the app's HTTP layer;
    /// tests inject a stub, which is the only way the pagination loop is exercisable without the
    /// network.
    typealias Fetch = @Sendable (URL) async throws -> (data: Data, headers: [String: String])

    static let liveFetch: Fetch = { url in
        try await httpDataWithHeaders(for: URLRequest(url: url), timeout: .seconds(15))
    }

    static func validate(_ ref: HFModelRef, fetch: @escaping Fetch = liveFetch) async throws -> Outcome {
        guard ref.repoID != LocalModelStore.curatedRepoID else { throw HFValidationError.curatedRepo }
        try await checkRepoAccessible(ref.repoID, fetch: fetch)
        guard let variant = ref.variant else {
            let entries = try await treeEntries(
                repoID: ref.repoID, path: nil, recursive: false, fetch: fetch)
            let candidates = entries.compactMap { $0.type == "directory" ? $0.path : nil }.sorted()
            return .chooseVariant(repoID: ref.repoID, candidates: candidates)
        }
        return .validated(try await validateVariant(repoID: ref.repoID, variant: variant, fetch: fetch))
    }

    /// Re-entry point once the user picks one of `.chooseVariant`'s candidates. Re-checks repo
    /// access too — cheap, and guards against the repo turning gated/private between the two calls.
    static func validateChosenVariant(
        repoID: String, variant: String, fetch: @escaping Fetch = liveFetch
    ) async throws -> ValidatedModel {
        guard repoID != LocalModelStore.curatedRepoID else { throw HFValidationError.curatedRepo }
        try await checkRepoAccessible(repoID, fetch: fetch)
        return try await validateVariant(repoID: repoID, variant: variant, fetch: fetch)
    }

    // MARK: - Steps

    /// A body that doesn't decode is a failure, not a pass: `try?` here let a repo whose metadata
    /// shape changed — or an HTML error page riding a 200 — sail through the gate and fail much
    /// later inside the downloader, where the user has no idea what went wrong.
    private static func checkRepoAccessible(_ repoID: String, fetch: @escaping Fetch) async throws {
        guard let url = apiURL("models/\(repoID)") else { throw HFValidationError.server(0) }
        let (data, _) = try await request(url, fetch: fetch)
        guard let info = try? JSONDecoder().decode(RepoInfoResponse.self, from: data) else {
            throw HFValidationError.server(200)
        }
        if info.gated { throw HFValidationError.gated }
    }

    /// One combined recursive listing serves all three needs below: presence-check the three
    /// artifact folders, sum every file's `size` for the size label, and spot a `tokenizer.json`
    /// — no second request.
    static func validateVariant(
        repoID: String, variant: String, fetch: @escaping Fetch = liveFetch
    ) async throws -> ValidatedModel {
        let entries = try await treeEntries(
            repoID: repoID, path: variant, recursive: true, fetch: fetch)
        let presentDirectories = Set(
            entries.compactMap { entry -> String? in
                guard entry.type == "directory", let path = entry.path else { return nil }
                return URL(fileURLWithPath: path).lastPathComponent
            })
        let missing = requiredArtifacts.filter { !presentDirectories.contains($0) }
        guard missing.isEmpty else {
            throw HFValidationError.missingArtifacts(variant: variant, missing: missing)
        }
        let totalBytes = entries.filter { $0.type == "file" }.reduce(0) { $0 + ($1.size ?? 0) }
        let hasTokenizer = entries.contains {
            $0.path.map { URL(fileURLWithPath: $0).lastPathComponent == "tokenizer.json" } ?? false
        }
        return ValidatedModel(
            repoID: repoID, variant: variant,
            displayName: URL(fileURLWithPath: variant).lastPathComponent,
            sizeLabel: ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file),
            tokenizerNote: hasTokenizer
                ? nil
                : "This model doesn't include its own vocabulary file, so the standard built-in vocabulary will be used instead — usually fine."
        )
    }

    /// The tree endpoint pages: it caps a response and advertises the rest in a `Link` header. A
    /// single-page read of a large repo silently drops entries, which reads here as a perfectly good
    /// variant "missing required files" (and under-reports the size that feeds the free-space
    /// preflight). So every page is followed, up to ``maxTreePages``.
    static func treeEntries(
        repoID: String, path: String?, recursive: Bool, fetch: @escaping Fetch = liveFetch
    ) async throws -> [TreeEntry] {
        var urlPath = "models/\(repoID)/tree/main"
        if let path, !path.isEmpty { urlPath += "/\(path)" }
        guard let first = apiURL(urlPath, query: recursive ? [URLQueryItem(name: "recursive", value: "true")] : [])
        else {
            throw HFValidationError.server(0)
        }
        do {
            var collected: [TreeEntry] = []
            var next: URL? = first
            var pages = 0
            while let url = next, pages < maxTreePages {
                let (data, headers) = try await request(url, fetch: fetch)
                guard let entries = try? JSONDecoder().decode([TreeEntry].self, from: data) else {
                    throw HFValidationError.server(200)
                }
                collected += entries
                pages += 1
                next = nextPageURL(from: headers, relativeTo: url)
            }
            return collected
        } catch HFValidationError.server(404) {
            throw path.map { HFValidationError.variantNotFound($0) } ?? HFValidationError.server(404)
        }
    }

    /// The `rel="next"` target of an RFC 8288 `Link` header, or `nil` when the page is the last.
    /// Pure and internal so the header shapes (multiple links, single quotes, a relative URI) are
    /// unit-testable without a transport.
    static func nextPageURL(from headers: [String: String], relativeTo base: URL) -> URL? {
        guard let header = headers["link"] else { return nil }
        for link in header.split(separator: ",") {
            let parts = link.split(separator: ";")
            guard let target = parts.first?.trimmingCharacters(in: .whitespaces),
                target.hasPrefix("<"), target.hasSuffix(">")
            else { continue }
            let isNext = parts.dropFirst().contains { part in
                let normalized = part.replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "\"", with: "")
                    .replacingOccurrences(of: "'", with: "")
                return normalized == "rel=next"
            }
            guard isNext else { continue }
            let raw = String(target.dropFirst().dropLast())
            // Relative targets are legal in a `Link` header; resolve them against the page that
            // carried them rather than dropping the rest of the listing.
            return URL(string: raw, relativeTo: base)?.absoluteURL
        }
        return nil
    }

    // MARK: - Wire

    private static func apiURL(_ path: String, query: [URLQueryItem] = []) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "huggingface.co"
        components.path = "/api/\(path)"
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }

    /// Runs one `Fetch` — in production the app's HTTP layer (`Support/HTTPClient.swift`), a fresh
    /// ephemeral session per call rather than `URLSession.shared`'s pooled connections, which can
    /// go silently dead after a Wi-Fi/NAT blip. Maps `HTTPError` back onto this validator's own
    /// status-code semantics so call sites keep their existing 401/429/other handling.
    private static func request(
        _ url: URL, fetch: @escaping Fetch
    ) async throws -> (data: Data, headers: [String: String]) {
        do {
            return try await fetch(url)
        } catch let error as HTTPError {
            switch error {
            case .server(401, _): throw HFValidationError.notFoundPrivateOrGated
            case .server(429, _): throw HFValidationError.rateLimited
            case .server(let code, _): throw HFValidationError.server(code)
            case .timedOut: throw HFValidationError.offline
            case .invalidResponse, .unexpectedBody: throw HFValidationError.server(0)
            }
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
                throw HFValidationError.offline
            default:
                throw error
            }
        }
    }

    /// `gated` is JSON `false` when public, or a non-boolean value (`"auto"`, `"manual"`, …) for
    /// gated repos — any shape that isn't literally `false` reads as gated.
    private struct RepoInfoResponse: Decodable {
        let gated: Bool

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            gated = (try? container.decode(Bool.self, forKey: .gated)) ?? true
        }

        private enum CodingKeys: String, CodingKey { case gated }
    }

    struct TreeEntry: Decodable {
        let type: String
        /// The HF OpenAPI schema only guarantees `type` and `oid` on a tree entry — entries
        /// missing a `path` are skipped at each use site rather than failing the whole decode.
        let path: String?
        let size: Int?
    }
}

enum HFValidationError: LocalizedError {
    case curatedRepo
    case notFoundPrivateOrGated
    case gated
    case offline
    case rateLimited
    case variantNotFound(String)
    case missingArtifacts(variant: String, missing: [String])
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .curatedRepo:
            "This is the built-in model repo — pick one of its models from the list above instead of adding it as custom."
        case .notFoundPrivateOrGated:
            "Repo not found, private, or requires access."
        case .gated:
            "This repo is gated on Hugging Face — accept its license there first, then try again."
        case .offline:
            "No internet connection."
        case .rateLimited:
            "Hugging Face is rate-limiting requests — wait a moment and try again."
        case .variantNotFound(let variant):
            "\"\(variant)\" was not found in this repo."
        case .missingArtifacts(let variant, let missing):
            "\"\(variant)\" doesn't look like a WhisperKit-compatible model — it's missing required files (\(missing.joined(separator: ", ")))."
        case .server(let code):
            "Hugging Face returned an unexpected error (\(code))."
        }
    }
}
