import Foundation
import os

/// Category of a unified-log line. Each maps to a cached `os.Logger` and, when debug mode is on, to
/// the `category` field of the on-disk session log.
enum LogCategory: String {
    case app, debug, hotkey, pipeline, context
    case recorder, stt, transform, delivery
    case storage, disposal, mcp, tts
    var logger: Logger { Log.logger(for: self) }
}

/// Severity of a unified-log line — maps 1:1 to `os.Logger`'s levels and to the uppercase tag in the
/// file line.
enum LogLevel {
    case debug, info, notice, error, fault
    var osType: OSLogType {
        switch self {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .error: .error
        case .fault: .fault
        }
    }
    var tag: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .notice: "NOTICE"
        case .error: "ERROR"
        case .fault: "FAULT"
        }
    }
}

/// Correlates every line from one dictation. `id` is minted at `startRecording`; `generation` is the
/// `takeGeneration` at that instant. `short` is what appears in the file's `take=` field.
struct TakeTrace: Sendable {
    let id: UUID
    let generation: Int
    var pressedAt = ContinuousClock.now
    var short: String { String(id.uuidString.prefix(8)) }
}

/// Unified-log facade for the dictation pipeline. Always emits to the category's `os.Logger` (the
/// installed app's stderr goes to /dev/null, so `log show --predicate 'subsystem ==
/// "com.mikeben.vikyvoice"'` is the field-survivable trail); additionally, when debug mode is on,
/// `Log.event(…, persist:)` streams a full-content line to the current launch's session file.
enum Log {
    private static let subsystem = "com.mikeben.vikyvoice"
    private static let loggers: [LogCategory: Logger] = Dictionary(
        uniqueKeysWithValues: [
            LogCategory.app, .debug, .hotkey, .pipeline, .context, .recorder,
            .stt, .transform, .delivery, .storage, .disposal, .mcp, .tts,
        ]
        .map { ($0, Logger(subsystem: subsystem, category: $0.rawValue)) })
    static func logger(for c: LogCategory) -> Logger {
        loggers[c] ?? Logger(subsystem: subsystem, category: c.rawValue)
    }

    /// Milliseconds elapsed since `start`, for the timing fields in log lines.
    static func elapsedMs(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    /// The unified entry: always logs to the category's `os.Logger` with `.public` interpolation
    /// (full-content), and — when `persist` and debug mode is on — hands the line to the file sink.
    /// The message is eager (not `@autoclosure`): `os.Logger` always consumes it, so lazy
    /// construction would save nothing, and hot-path logging is banned by design.
    static func event(
        _ category: LogCategory, _ level: LogLevel, _ message: String,
        persist: Bool = true, take: TakeTrace? = nil
    ) {
        category.logger.log(level: level.osType, "\(message, privacy: .public)")
        if persist, DebugSink.isEnabled {
            DebugSink.submit(category: category, level: level, message: message, take: take)
        }
    }
}
