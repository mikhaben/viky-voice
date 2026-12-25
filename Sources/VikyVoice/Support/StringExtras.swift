import Foundation

extension String {
    /// Caps the string to `limit` characters, appending an ellipsis when it had to cut. Used to keep
    /// long payloads (transcripts, provider response bodies) bounded in log lines.
    func truncated(to limit: Int) -> String {
        count > limit ? String(prefix(limit)) + "…" : self
    }
}
