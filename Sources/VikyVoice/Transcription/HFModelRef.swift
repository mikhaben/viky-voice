import Foundation

/// A parsed reference to a Hugging Face model repo, optionally pinned to one variant folder —
/// the result of interpreting whatever the user pastes into "Add from Hugging Face…".
struct HFModelRef: Equatable {
    let repoID: String
    let variant: String?
}

enum HFModelRefError: LocalizedError {
    case empty
    case unsupportedHost(String)
    case malformed

    var errorDescription: String? {
        switch self {
        case .empty: "Enter a Hugging Face repo link or \"org/repo\"."
        case .unsupportedHost(let host):
            "\"\(host)\" is not huggingface.co — paste a Hugging Face repo link or \"org/repo\"."
        case .malformed: "Couldn't parse that as a Hugging Face repo link or \"org/repo\"."
        }
    }
}

/// Accepts exactly the four forms `WhisperKit.download` and the Hub REST API can act on: a bare
/// `org/repo` id; a repo URL (`https://huggingface.co/org/repo`); a `tree` URL pinning a variant
/// folder (`.../tree/{rev}/{variantPath}`); a `blob` URL pointing at a file inside one
/// (`.../blob/{rev}/{path/file}`, where the file's parent folder is taken as the variant). Any
/// other host is rejected before this ever reaches the network.
enum HFModelRefParser {
    /// `hf.co` is Hugging Face's own official short domain (307-redirects to `huggingface.co`) —
    /// accepted as equivalent, alongside the `www.` variant.
    private static let acceptedHosts: Set<String> = ["huggingface.co", "www.huggingface.co", "hf.co"]

    static func parse(_ raw: String) throws -> HFModelRef {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HFModelRefError.empty }

        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
            return try parseBareID(trimmed)
        }
        guard Self.acceptedHosts.contains(host.lowercased()) else { throw HFModelRefError.unsupportedHost(host) }

        var segments = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count >= 2, segments[0...1].allSatisfy(isSafePathSegment) else {
            throw HFModelRefError.malformed
        }
        let repoID = "\(segments[0])/\(segments[1])"
        segments.removeFirst(2)

        guard !segments.isEmpty else { return HFModelRef(repoID: repoID, variant: nil) }

        let kind = segments.removeFirst()  // "tree" or "blob"
        guard kind == "tree" || kind == "blob", !segments.isEmpty else { throw HFModelRefError.malformed }
        segments.removeFirst()  // revision — validation always resolves against "main"

        guard !segments.isEmpty else { return HFModelRef(repoID: repoID, variant: nil) }
        if kind == "blob" { segments.removeLast() }  // drop the filename; its parent folder is the variant
        guard !segments.isEmpty else { return HFModelRef(repoID: repoID, variant: nil) }
        guard segments.allSatisfy(isSafePathSegment) else { throw HFModelRefError.malformed }
        return HFModelRef(repoID: repoID, variant: segments.joined(separator: "/"))
    }

    private static func parseBareID(_ raw: String) throws -> HFModelRef {
        let segments = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count == 2, segments.allSatisfy(isSafePathSegment) else { throw HFModelRefError.malformed }
        return HFModelRef(repoID: "\(segments[0])/\(segments[1])", variant: nil)
    }

    /// Rejects "." and ".." path segments in a repoID or variant path — either would resolve
    /// outside the intended on-disk model directory once joined into a real filesystem path.
    /// Empty segments are already dropped by `omittingEmptySubsequences`.
    private static func isSafePathSegment(_ segment: String) -> Bool {
        segment != "." && segment != ".."
    }
}
