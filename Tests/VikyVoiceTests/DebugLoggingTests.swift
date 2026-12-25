import Foundation
import Testing

@testable import VikyVoice

/// Pins the load-bearing testable units of the debug file sink: the line format, rotation-victim
/// selection, lock-ordered ingest, and secret redaction. Per [[keychain-test-hazard]], nothing here
/// writes real settings/Keychain or touches the real Debug Logs folder — all inputs are injected and
/// the sink instance used for ordering is a fresh actor drained in-memory (never `open`ed).
@Suite("Debug logging")
struct DebugLoggingTests {

    // MARK: Line format

    @Test("a line with a take renders the 6-field pipe shape and correlation fields")
    func lineFormatWithTake() throws {
        let id = try #require(UUID(uuidString: "8F7E2C1A-1234-5678-9ABC-DEF012345678"))
        let take = TakeTrace(id: id, generation: 42)
        // Integer-second Date → .000 fractional (no rounding ambiguity in the assertion).
        let date = Date(timeIntervalSince1970: 1_690_000_000)
        let line = DebugFileSink.line(
            session: "7D3C91A2", date, .info, .recorder, take,
            "recording.stop finalized=true wallMs=2534")

        let fields = line.components(separatedBy: " | ")
        #expect(fields.count == 6)
        #expect(fields[1] == "INFO")
        #expect(fields[2] == "recorder")
        #expect(fields[3] == "session=7D3C91A2 take=8F7E2C1A gen=42")
        #expect(fields[4] == "recording.stop")
        #expect(fields[5] == "finalized=true wallMs=2534")
        // Field 0 is a UTC RFC-3339 millisecond timestamp.
        #expect(
            fields[0].range(
                of: "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}\\.\\d{3}Z$", options: .regularExpression) != nil)
    }

    @Test("a nil take renders take=- gen=- and splits event from payload")
    func lineFormatNoTake() {
        let line = DebugFileSink.line(
            session: "7D3C91A2", Date(), .notice, .app, nil, "app.launch pid=1")
        let fields = line.components(separatedBy: " | ")
        #expect(fields.count == 6)
        #expect(fields[2] == "app")
        #expect(fields[3] == "session=7D3C91A2 take=- gen=-")
        #expect(fields[4] == "app.launch")
        #expect(fields[5] == "pid=1")
    }

    @Test("a message with no payload yields an empty final field")
    func lineFormatEventOnly() {
        let line = DebugFileSink.line(session: "S", Date(), .info, .tts, nil, "vad.started")
        let fields = line.components(separatedBy: " | ")
        #expect(fields.count == 6)
        #expect(fields[4] == "vad.started")
        #expect(fields[5] == "")
    }

    // MARK: Rotation

    @Test("rotation selects the oldest count-keep files and nothing outside the pattern")
    func victimsSelectsOldest() {
        var names = (0..<103).map {
            "VikyVoice-debug-2026072400\(String(format: "%04d", $0))Z-p1-sAAAAAAAA.log"
        }
        names.append("something-else.log")  // no prefix
        names.append("VikyVoice-debug-notalog.txt")  // wrong suffix
        names.append("prefix-VikyVoice-debug-x.log")  // prefix not at start

        let victims = DebugFileSink.victims(from: names, keep: 100)
        #expect(victims.count == 3)
        #expect(
            victims == [
                "VikyVoice-debug-2026072400\(String(format: "%04d", 0))Z-p1-sAAAAAAAA.log",
                "VikyVoice-debug-2026072400\(String(format: "%04d", 1))Z-p1-sAAAAAAAA.log",
                "VikyVoice-debug-2026072400\(String(format: "%04d", 2))Z-p1-sAAAAAAAA.log",
            ])
        #expect(victims.contains("something-else.log") == false)
        #expect(victims.contains("VikyVoice-debug-notalog.txt") == false)
        #expect(victims.contains("prefix-VikyVoice-debug-x.log") == false)
    }

    @Test("a folder at or under the keep limit selects nothing")
    func victimsUnderLimit() {
        let names = (0..<100).map {
            "VikyVoice-debug-2026072400\(String(format: "%04d", $0))Z-p1-sAAAAAAAA.log"
        }
        #expect(DebugFileSink.victims(from: names, keep: 100).isEmpty)
    }

    // MARK: Lock-ordered ingest

    @Test("concurrent enqueue preserves per-producer order and loses nothing")
    func enqueueOrdering() async {
        let sink = DebugFileSink()
        let stream = sink.makeIngressStream()
        let producers = 10
        let perProducer = 100

        await withTaskGroup(of: Void.self) { group in
            for t in 0..<producers {
                group.addTask {
                    for n in 0..<perProducer {
                        sink.enqueue(
                            SinkLine(
                                date: Date(), level: .info, category: .app, take: nil, message: "\(t):\(n)"))
                    }
                }
            }
        }
        sink.finishIngress()

        var pairs: [(Int, Int)] = []
        for await line in stream {
            let c = line.message.split(separator: ":")
            pairs.append((Int(c[0]) ?? -1, Int(c[1]) ?? -1))
        }

        #expect(pairs.count == producers * perProducer)
        // The single lock-ordered stream never reorders a producer's own sequence, and drops nothing.
        for t in 0..<producers {
            #expect(pairs.filter { $0.0 == t }.map(\.1) == Array(0..<perProducer))
        }
    }

    // MARK: Redaction

    @Test("url redaction drops query and fragment")
    func urlRedactionQueryFragment() {
        let out = LogRedact.url("https://host/v1?key=SECRET#frag")
        #expect(out == "https://host/v1")
        #expect(out.contains("SECRET") == false)
        #expect(out.contains("frag") == false)
    }

    @Test("url redaction strips user-info credentials")
    func urlRedactionUserInfo() {
        let out = LogRedact.url("https://alice:hunter2@host/path")
        #expect(out.contains("hunter2") == false)
        #expect(out.contains("alice") == false)
        #expect(out.contains("host/path"))
    }

    @Test("message redaction masks a bearer token but keeps the label")
    func messageRedactionBearer() {
        let out = LogRedact.message("Authorization: Bearer sk-abc123def456ghi")
        #expect(out.contains("sk-abc123def456ghi") == false)
        #expect(out.contains("***"))
        #expect(out.contains("Authorization:"))
    }

    @Test("message redaction masks percent-encoded bearer credentials")
    func messageRedactionPercentEncodedBearer() {
        let token = "sk-percentEncoded123456"
        let out = LogRedact.message("authorization=Bearer%20\(token)")
        #expect(out.contains(token) == false)
        #expect(out.contains("authorization="))
    }

    @Test("message redaction masks Basic credentials")
    func messageRedactionBasicCredentials() {
        let credential = "dXNlcjpwYXNzd29yZA=="
        let out = LogRedact.message("Authorization: Basic \(credential)")
        #expect(out.contains(credential) == false)
        #expect(out.contains("Authorization:"))
    }

    @Test("message redaction masks short Google AI keys")
    func messageRedactionShortGoogleKey() {
        let key = "AIza12345678901234567890"
        let out = LogRedact.message("google key \(key) rejected")
        #expect(out.contains(key) == false)
        #expect(out.contains("rejected"))
    }

    @Test("message redaction masks provider api-key header values")
    func messageRedactionHeaders() {
        let out = LogRedact.message("xi-api-key: xi9f8e7d6c5b4a3210zz")
        #expect(out.contains("xi9f8e7d6c5b4a3210zz") == false)
        #expect(out.contains("xi-api-key:"))
    }

    @Test("message redaction masks the JSON-quoted Authorization bearer form")
    func messageRedactionJSONAuthorization() {
        let out = LogRedact.message(#""Authorization": "Bearer gsk_ABCDEFGHIJKLMNOPQRSTUVWX""#)
        #expect(out.contains("gsk_ABCDEFGHIJKLMNOPQRSTUVWX") == false)
        #expect(out.contains("***"))
        #expect(out.contains("Authorization"))
    }

    @Test("message redaction masks standalone gsk_ and xai- key tokens")
    func messageRedactionKeyPrefixes() {
        let groq = LogRedact.message("used gsk_ABCDEFGHIJKLMNOPQRSTUVWXYZ012345 today")
        #expect(groq.contains("gsk_ABCDEFGHIJKLMNOPQRSTUVWXYZ012345") == false)
        #expect(groq.contains("***"))
        let xai = LogRedact.message("used xai-ABCDEFGHIJKLMNOPQRSTUVWXYZ012345 today")
        #expect(xai.contains("xai-ABCDEFGHIJKLMNOPQRSTUVWXYZ012345") == false)
        #expect(xai.contains("***"))
    }

    @Test("message redaction leaves ordinary transcript text untouched")
    func messageRedactionKeepsOrdinaryText() {
        // No `authorization:` label, and the bare `gsk`/`xai`/`sk` words miss the length-bounded
        // key patterns — nothing should be masked.
        let text = "Let's discuss the gsk protocol and xai research before we talk."
        #expect(LogRedact.message(text) == text)
    }

    // MARK: String.truncated

    @Test("truncated keeps the string at or under the limit and ellipsizes only when it cuts")
    func stringTruncatedBoundary() {
        #expect("abc".truncated(to: 5) == "abc")
        #expect("abcde".truncated(to: 5) == "abcde")  // exactly at the limit: unchanged
        #expect("abcdef".truncated(to: 5) == "abcde…")
        #expect("".truncated(to: 0) == "")
    }

    // MARK: Eager continuation (launch-window buffering)

    @Test("a line submitted right after makeIngressStream buffers instead of dropping")
    func eagerContinuationBuffersEarlyLines() async {
        // Fix #1 in unit form: `makeIngressStream` installs the continuation synchronously, so a line
        // enqueued before any async `open`/drain still lands. (The full open/close lifecycle is
        // exercised end-to-end against an injected temp directory in the File-lifecycle tests below.)
        let sink = DebugFileSink()
        let stream = sink.makeIngressStream()
        sink.enqueue(
            SinkLine(
                date: Date(), level: .info, category: .app, take: nil, message: "app.launch early"))
        sink.finishIngress()

        var messages: [String] = []
        for await line in stream { messages.append(line.message) }
        #expect(messages == ["app.launch early"])
    }

    // MARK: File lifecycle (injected temp directory)

    /// A unique temp directory per test — parallel/randomized-safe, and never the real Debug Logs
    /// folder ([[keychain-test-hazard]] covers Keychain and the app-support dir, not an isolated temp
    /// dir). The caller removes it.
    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "vv-debug-\(UUID().uuidString)")
    }

    /// Reads the single session log the sink wrote in `dir`.
    private func readSessionLog(in dir: URL) throws -> String {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("VikyVoice-debug-") && $0.hasSuffix(".log") }
        let name = try #require(names.first)
        return try String(contentsOf: dir.appending(path: name), encoding: .utf8)
    }

    @Test("open→enqueue→flushAndClose writes buffered and live lines to a real file, tail intact")
    func lifecycleWritesAllLinesToFile() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = DebugFileSink(directory: dir)

        // Mirror the controller's eager pattern: install the continuation, buffer an early line, THEN open.
        // Single-token messages: `line()` splits a message on its first space into event|payload, so a
        // spaced message would render as two fields and defeat a substring match.
        let stream = sink.makeIngressStream()
        sink.enqueue(SinkLine(date: Date(), level: .info, category: .app, take: nil, message: "earlyLaunchLine"))
        await sink.open(session: "TESTSESS", stream: stream)
        // A burst enqueued right before close proves flushAndClose drains the tail rather than dropping it.
        for n in 0..<50 {
            sink.enqueue(SinkLine(date: Date(), level: .info, category: .app, take: nil, message: "burstLine\(n)"))
        }
        sink.finishIngress()
        await sink.flushAndClose()

        let contents = try readSessionLog(in: dir)
        #expect(contents.contains("earlyLaunchLine"))  // the pre-open buffered line landed
        #expect(contents.contains("burstLine0"))
        #expect(contents.contains("burstLine49"))  // the tail wasn't dropped on close
        #expect(contents.split(separator: "\n").count == 51)  // early line + 50, nothing lost or spurious
    }

    @Test("sink schedules a one-shot flush only after writes and stays idle otherwise")
    func oneShotFlushSchedulesOnlyOnWrite() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = DebugFileSink(directory: dir)
        let stream = sink.makeIngressStream()
        await sink.open(session: "ONESHOT", stream: stream)
        #expect(await sink.hasScheduledFlush == false)

        sink.enqueue(SinkLine(date: Date(), level: .info, category: .app, take: nil, message: "deferredInfoLine"))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await sink.hasScheduledFlush)

        try? await Task.sleep(for: .milliseconds(1200))
        #expect(await sink.hasScheduledFlush == false)
        let midContents = try readSessionLog(in: dir)
        #expect(midContents.contains("deferredInfoLine"))

        sink.finishIngress()
        await sink.flushAndClose()
    }

    @Test("re-opening the sink after a close resumes logging to the session file")
    func reopenAfterCloseResumesLogging() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = DebugFileSink(directory: dir)

        var stream = sink.makeIngressStream()
        await sink.open(session: "TESTSESS", stream: stream)
        sink.enqueue(SinkLine(date: Date(), level: .info, category: .app, take: nil, message: "firstCycleLine"))
        sink.finishIngress()
        await sink.flushAndClose()

        // Re-enable: a new continuation + open must resume without hanging or leaking the handle.
        stream = sink.makeIngressStream()
        await sink.open(session: "TESTSESS", stream: stream)
        sink.enqueue(SinkLine(date: Date(), level: .info, category: .app, take: nil, message: "secondCycleLine"))
        sink.finishIngress()
        await sink.flushAndClose()

        let contents = try readSessionLog(in: dir)
        #expect(contents.contains("firstCycleLine"))
        #expect(contents.contains("secondCycleLine"))  // the second open appended — logging resumed
    }

    @Test("open rotates the folder, permanently deleting the oldest beyond the keep limit")
    func openRotatesOldestOnDisk() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Seed keep+5 matching files with sortable timestamps; the 5 oldest must be pruned on open.
        let seeded = (0..<105).map {
            "VikyVoice-debug-20200101T00000\(String(format: "%04d", $0))Z-p1-sSEEDAAAA.log"
        }
        for name in seeded {
            FileManager.default.createFile(atPath: dir.appending(path: name).path, contents: nil)
        }
        let sink = DebugFileSink(directory: dir)
        let stream = sink.makeIngressStream()
        await sink.open(session: "TESTSESS", stream: stream)  // rotate() runs inside open
        sink.finishIngress()
        await sink.flushAndClose()

        let survivors = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        for i in 0..<5 { #expect(survivors.contains(seeded[i]) == false) }  // 5 oldest pruned
        #expect(survivors.contains(seeded[5]))  // the 101st-oldest survives
        #expect(survivors.contains(seeded[104]))  // newest seed survives
    }

    @MainActor
    @Test("serialized open/close survives a fast off→on toggle without dropping post-re-enable logging")
    func serializedToggleKeepsLoggingHealthy() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = DebugFileSink(directory: dir)
        let queue = SerialTaskQueue()

        // Replicate DebugModeController's drive exactly: eager continuation install on enable, and
        // open/close serialized through the queue. The old bug (flushAndClose finishing the ingress)
        // would let the queued close clobber the re-enable's continuation and drop "after re-enable".
        func enable() {
            let stream = sink.makeIngressStream()
            queue.enqueue { await sink.open(session: "TESTSESS", stream: stream) }
        }
        func disable() {
            sink.finishIngress()
            queue.enqueue { await sink.flushAndClose() }
        }

        enable()
        sink.enqueue(SinkLine(date: Date(), level: .info, category: .app, take: nil, message: "cycleOneLine"))
        disable()
        enable()  // fast re-enable right behind the disable
        await queue.run {}  // drain the serialized queue: open, close, re-open all complete

        sink.enqueue(SinkLine(date: Date(), level: .info, category: .app, take: nil, message: "afterReEnableLine"))
        sink.finishIngress()
        await sink.flushAndClose()

        let contents = try readSessionLog(in: dir)
        #expect(contents.contains("cycleOneLine"))
        #expect(contents.contains("afterReEnableLine"))  // logging survived the fast toggle
    }

    @Test("a Google AIza key is masked like the sk-/gsk_/xai- families")
    func googleKeyMasked() {
        let key = "AIza" + "SyA1bC3dE5fG7hI9jK1lM2nO4pQ6rS8tU9v"
        let out = LogRedact.message("google error: key \(key) rejected")
        #expect(!out.contains(key), "the raw AIza key must not survive redaction: \(out)")
        #expect(out.contains("***"))
    }
}
