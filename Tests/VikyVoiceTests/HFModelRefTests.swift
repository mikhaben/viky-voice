import Foundation
import Testing

@testable import VikyVoice

@Suite("HFModelRefParser")
struct HFModelRefTests {
    @Test("a normal repo URL parses with no variant")
    func normalRepoURL() throws {
        let ref = try HFModelRefParser.parse("https://huggingface.co/openai/whisper-tiny")
        #expect(ref.repoID == "openai/whisper-tiny")
        #expect(ref.variant == nil)
    }

    @Test("a host with different casing is accepted")
    func hostIsCaseInsensitive() throws {
        let ref = try HFModelRefParser.parse("https://HuggingFace.co/openai/whisper-tiny")
        #expect(ref.repoID == "openai/whisper-tiny")
    }

    @Test("a tree URL parses the variant path")
    func treeURLWithVariant() throws {
        let ref = try HFModelRefParser.parse(
            "https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-tiny")
        #expect(ref.repoID == "argmaxinc/whisperkit-coreml")
        #expect(ref.variant == "openai_whisper-tiny")
    }

    @Test("a '..' traversal attempt in the variant path is rejected")
    func traversalRejected() {
        #expect(throws: HFModelRefError.self) {
            try HFModelRefParser.parse("https://huggingface.co/openai/whisper-tiny/tree/main/..")
        }
    }

    @Test("a '.' segment in the variant path is rejected")
    func dotSegmentRejected() {
        #expect(throws: HFModelRefError.self) {
            try HFModelRefParser.parse("https://huggingface.co/openai/whisper-tiny/tree/main/./weird")
        }
    }
}

/// The tree endpoint pages a large listing and advertises the rest in a `Link` header. Reading
/// only the first page drops entries, which surfaces as a perfectly good repo "missing required
/// files" — and under-reports the size that feeds the free-space preflight.
@Suite("HFValidator tree pagination")
struct HFValidatorPaginationTests {
    private static let pageOne = #"""
        [{"type":"directory","path":"v/MelSpectrogram.mlmodelc"},
         {"type":"file","path":"v/MelSpectrogram.mlmodelc/model.mil","size":100}]
        """#
    private static let pageTwo = #"""
        [{"type":"directory","path":"v/AudioEncoder.mlmodelc"},
         {"type":"directory","path":"v/TextDecoder.mlmodelc"},
         {"type":"file","path":"v/tokenizer.json","size":25}]
        """#

    /// A stub transport: each call answers with the next scripted (body, headers) pair and records
    /// the URL it was asked for.
    private final class Stub: @unchecked Sendable {
        private var pages: [(String, [String: String])]
        private(set) var requested: [URL] = []
        init(_ pages: [(String, [String: String])]) { self.pages = pages }

        func fetch(_ url: URL) async throws -> (data: Data, headers: [String: String]) {
            requested.append(url)
            guard !pages.isEmpty else { throw HFValidationError.server(500) }
            let (body, headers) = pages.removeFirst()
            return (Data(body.utf8), headers)
        }
    }

    @Test("a two-page listing is followed to the end and yields the union of both pages")
    func followsLinkNext() async throws {
        let next = "https://huggingface.co/api/models/a/b/tree/main/v?recursive=true&cursor=ZXlK"
        let stub = Stub([
            (Self.pageOne, ["link": "<\(next)>; rel=\"next\""]),
            (Self.pageTwo, [:]),
        ])
        let model = try await HFValidator.validateVariant(
            repoID: "a/b", variant: "v", fetch: { try await stub.fetch($0) })
        // The three required artifacts are split across the two pages: a single-page read would
        // have thrown `missingArtifacts` for the two on page two.
        #expect(model.variant == "v")
        // `tokenizer.json` also lives on page two, so the note is absent only if page two was read.
        #expect(model.tokenizerNote == nil)
        #expect(stub.requested.count == 2)
        #expect(stub.requested.last?.absoluteString == next)
    }

    @Test("a listing with no next link stops after one page")
    func stopsWithoutLinkHeader() async throws {
        let stub = Stub([(Self.pageOne, [:])])
        let entries = try await HFValidator.treeEntries(
            repoID: "a/b", path: "v", recursive: true, fetch: { try await stub.fetch($0) })
        #expect(entries.count == 2)
        #expect(stub.requested.count == 1)
    }

    @Test("rel=\"next\" is picked out of a multi-link header, and other rels are ignored")
    func parsesLinkHeaderShapes() throws {
        let base = try #require(URL(string: "https://huggingface.co/api/models/a/b/tree/main"))
        let header = "<https://x.test/prev>; rel=\"prev\", <https://x.test/next>; rel=\"next\""
        #expect(
            HFValidator.nextPageURL(from: ["link": header], relativeTo: base)?.absoluteString
                == "https://x.test/next")
        // Only `rel="next"` continues the walk.
        #expect(
            HFValidator.nextPageURL(
                from: ["link": "<https://x.test/last>; rel=\"last\""], relativeTo: base) == nil)
        #expect(HFValidator.nextPageURL(from: [:], relativeTo: base) == nil)
        // A relative target resolves against the page that carried it rather than being dropped.
        #expect(
            HFValidator.nextPageURL(
                from: ["link": "</api/models/a/b/tree/main?cursor=z>; rel=next"], relativeTo: base)?
                .absoluteString == "https://huggingface.co/api/models/a/b/tree/main?cursor=z")
    }

    @Test("a repo whose metadata doesn't decode is refused, not waved through")
    func undecodableRepoInfoFails() async {
        let stub = Stub([("<html>nope</html>", [:])])
        await #expect(throws: HFValidationError.self) {
            try await HFValidator.validate(
                HFModelRef(repoID: "a/b", variant: nil), fetch: { try await stub.fetch($0) })
        }
    }
}
