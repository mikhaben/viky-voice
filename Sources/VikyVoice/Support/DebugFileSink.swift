import Foundation
import os

/// One event on its way to the file. Timestamped at `submit` time so the line reflects when it was
/// logged, not when the serialized actor got to it.
struct SinkLine: Sendable {
    let date: Date
    let level: LogLevel
    let category: LogCategory
    let take: TakeTrace?
    let message: String
}

/// The off-main file sink: owns the sole `FileHandle` and buffer, formats each line, flushes on a
/// cadence, rotates the folder to ≤100 files, and caps one session at 50 MiB. Ingestion is a
/// nonisolated `enqueue` that yields under a lock into a bounded stream (source-ordered, backpressured
/// without ever blocking the caller); a single drain task on the actor appends in that order.
actor DebugFileSink {
    nonisolated static let logsDirectory =
        Store.appSupportDirectory.appending(path: "Debug Logs")

    /// Value-type (Sendable) formatter — safe to share across the actor and test threads, unlike the
    /// reference-type `ISO8601DateFormatter`. UTC, millisecond fractional seconds (`…T…:…:….482Z`).
    nonisolated static let timestampStyle =
        Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt)

    private static let maxSessionBytes = 50 * 1024 * 1024  // 50 MiB per-session hard cap
    private static let flushThreshold = 64 * 1024  // 64 KiB
    private static let keepFiles = 100

    /// The continuation + drop counter, guarded by one lock so `enqueue`'s single `yield` is
    /// serialized in source order. Nonisolated so `enqueue` never hops onto the actor.
    private struct Ingress {
        var cont: AsyncStream<SinkLine>.Continuation?
        var dropped: UInt64 = 0
    }
    private nonisolated let ingress = OSAllocatedUnfairLock(initialState: Ingress())

    private var handle: FileHandle?
    private var pending = Data()
    private var bytesThisSession = 0
    private var truncated = false
    /// Stable across a re-enable in the same launch so the second `open` appends to the same file.
    private var sessionFilename: String?
    private var drain: Task<Void, Never>?
    private var scheduledFlush: Task<Void, Never>?
    var hasScheduledFlush: Bool { scheduledFlush != nil }

    /// Where session logs are written — the app-support "Debug Logs" folder in production. A test
    /// injects a temp directory so the real open→rotate→re-open→close lifecycle can be exercised
    /// without touching the user's actual folder (which the suite otherwise forbids).
    nonisolated let directory: URL

    init(directory: URL = DebugFileSink.logsDirectory) {
        self.directory = directory
    }

    // MARK: Nonisolated ingest

    /// Hands one line to the sink from any isolation. Holds the lock across the single `yield` so
    /// concurrent submits are ordered; a full bounded buffer drops the newest line and counts it.
    nonisolated func enqueue(_ line: SinkLine) {
        ingress.withLock { g in
            if case .dropped = g.cont?.yield(line) { g.dropped &+= 1 }
        }
    }

    /// Creates the bounded ingest stream and installs its continuation. Called synchronously by
    /// `DebugModeController` on enable (before the async `open` runs, so early lines buffer) — it then
    /// hands the stream to `open` — and by tests (which drain it in-memory).
    nonisolated func makeIngressStream() -> AsyncStream<SinkLine> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: SinkLine.self, bufferingPolicy: .bufferingOldest(4096))
        ingress.withLock { $0.cont = continuation }
        return stream
    }

    /// Ends the stream so a drain loop exits naturally.
    nonisolated func finishIngress() {
        ingress.withLock {
            $0.cont?.finish()
            $0.cont = nil
        }
    }

    // MARK: Lifecycle

    /// Starts writing over `stream` — the continuation for which the caller (`DebugModeController` on
    /// enable) already installed synchronously, so lines submitted before this async body runs buffer
    /// into it rather than dropping. A fresh enable after the 50 MiB cap latched (`truncated`) clears
    /// the latch and rolls to a new file so re-enabling resumes logging.
    func open(session: String, stream: AsyncStream<SinkLine>) async {
        guard handle == nil else { return }
        if truncated {
            truncated = false
            sessionFilename = nil
            bytesThisSession = 0
        }
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            // the continuation is already live; a disposal line here buffers into the stream and lands once the handle opens
            rotate()

            let name: String
            if let existing = sessionFilename {
                name = existing
            } else {
                name = Self.filename(session: session, date: Date())
                sessionFilename = name
            }
            let url = directory.appending(path: name)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(
                    atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let h = try FileHandle(forWritingTo: url)
            try h.seekToEnd()
            handle = h

            drain = Task { [self] in
                for await line in stream { self.append(line) }
            }
        } catch {
            // File sink unavailable this session; os.Logger still carries everything.
            Log.event(.debug, .fault, "debug.sink.openFailed error=\(error.localizedDescription)", persist: false)
            handle = nil
        }
    }

    /// Drains every buffered line, then closes. Order is load-bearing: `await drain?.value` (lets the
    /// `for await` consume the tail) → flush → close. Cancelling the drain first would lose the
    /// buffered tail. The caller must have already `finishIngress()`d so the stream can terminate and
    /// the drain can exit — draining an unfinished stream would hang here.
    func flushAndClose() async {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        await drain?.value
        drain = nil
        flush()
        try? handle?.close()
        handle = nil
    }

    // MARK: Append / flush

    private func append(_ line: SinkLine) {
        guard handle != nil, !truncated else { return }
        write(
            Self.line(
                session: DebugSink.sessionShort, line.date, line.level, line.category, line.take, line.message))

        let dropped = ingress.withLock { g -> UInt64 in
            let d = g.dropped
            g.dropped = 0
            return d
        }
        if dropped > 0 {
            write(
                Self.line(
                    session: DebugSink.sessionShort, Date(), .notice, .debug, nil,
                    "debug.eventsDropped count=\(dropped)"))
        }

        if bytesThisSession > Self.maxSessionBytes {
            write(
                Self.line(
                    session: DebugSink.sessionShort, Date(), .error, .debug, nil,
                    "debug.file.truncated bytes=\(bytesThisSession)"))
            flush()
            try? handle?.close()
            handle = nil
            truncated = true
            return
        }
        if pending.count >= Self.flushThreshold || line.level == .error || line.level == .fault {
            flush()
        } else {
            scheduleFlushIfNeeded()
        }
    }

    private func scheduleFlushIfNeeded() {
        guard scheduledFlush == nil, !pending.isEmpty else { return }
        scheduledFlush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.runScheduledFlush()
        }
    }

    private func runScheduledFlush() {
        scheduledFlush = nil
        flush()
    }

    private func write(_ text: String) {
        let bytes = Data((text + "\n").utf8)
        pending.append(bytes)
        bytesThisSession += bytes.count
    }

    private func flush() {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        guard !pending.isEmpty else { return }
        try? handle?.write(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
    }

    // MARK: Rotation

    private func rotate() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return }
        let doomed = Self.victims(from: names, keep: Self.keepFiles)
        guard !doomed.isEmpty else { return }
        // Debug logs are regenerable ephemeral cache — delete permanently rather than clutter the
        // Trash (unlike user recordings, which honor `deleteToTrash`).
        FileDisposal.dispose(doomed.map { directory.appending(path: $0) }, toTrash: false)
    }

    /// The session files to prune so at most `keep` remain — the oldest `count - keep`. Pure: matches
    /// only the app's `VikyVoice-debug-*.log` pattern, sorts oldest-first. The embedded launch
    /// timestamp is fixed-width and zero-padded and sits immediately after the constant prefix, so a
    /// lexicographic sort of the whole name is chronological — no date parsing needed.
    static func victims(from names: [String], keep: Int) -> [String] {
        let matching = names.filter { $0.hasPrefix("VikyVoice-debug-") && $0.hasSuffix(".log") }
        guard matching.count > keep else { return [] }
        return Array(matching.sorted().prefix(matching.count - keep))
    }

    // MARK: Formatting (pure)

    /// `VikyVoice-debug-<launchTimestampUTC>-p<pid>-s<session>.log`. The timestamp is the RFC-3339
    /// line stamp with `:`/`-` stripped (`20260724T164231.482Z`) — filesystem-safe and
    /// lexicographically sortable, which is what `victims` relies on.
    static func filename(session: String, date: Date) -> String {
        let stamp = date.formatted(timestampStyle)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        return "VikyVoice-debug-\(stamp)-p\(ProcessInfo.processInfo.processIdentifier)-s\(session).log"
    }

    /// Builds one 6-field pipe-separated line: `<iso-ms> | <LEVEL> | <category> | session=… take=…
    /// gen=… | <event> | <payload>`. Pure and Sendable-safe (formats the Date with the shared
    /// Sendable `ISO8601FormatStyle`), so it is unit-testable without a `FileHandle`. `event` is the
    /// first whitespace token of `message`; `payload` the remainder. A nil take yields `take=- gen=-`.
    static func line(
        session: String, _ date: Date, _ level: LogLevel, _ category: LogCategory,
        _ take: TakeTrace?, _ message: String
    ) -> String {
        let ts = date.formatted(timestampStyle)
        let takeShort = take?.short ?? "-"
        let gen = take.map { String($0.generation) } ?? "-"
        let (event, payload) = split(message)
        return
            "\(ts) | \(level.tag) | \(category.rawValue) | session=\(session) take=\(takeShort) gen=\(gen) | \(event) | \(payload)"
    }

    /// Event name (first whitespace-delimited token) and payload (remainder).
    static func split(_ message: String) -> (event: String, payload: String) {
        guard let sp = message.firstIndex(of: " ") else { return (message, "") }
        return (String(message[..<sp]), String(message[message.index(after: sp)...]))
    }
}
