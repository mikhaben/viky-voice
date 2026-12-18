import VikyEngineAppleSupport

/// Keeps the app's logging call sites on the engine's single redaction implementation.
enum LogRedact {
    static func url(_ raw: String) -> String {
        Redaction.url(raw)
    }

    static func message(_ raw: String) -> String {
        Redaction.message(raw)
    }
}
