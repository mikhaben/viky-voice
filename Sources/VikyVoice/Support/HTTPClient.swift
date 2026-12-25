import Foundation
import VikyEngineAppleSupport
import VikyEngineCore

enum HTTPError: LocalizedError {
    case invalidResponse
    case server(Int, String)
    case timedOut
    case unexpectedBody(endpoint: String, body: String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Invalid response from the server."
        case .server(let code, let message): "Server error \(code): \(message)"
        case .timedOut: "The request timed out. Check your connection and try again."
        case .unexpectedBody(let endpoint, let body): "Unexpected response from \(endpoint): \(body)"
        }
    }
}

/// Builds a JSON POST request: sets the method, `Content-Type: application/json`, the caller's
/// headers (auth scheme, provider-specific extras like `anthropic-version`), and the encoded body.
func jsonPOSTRequest(url: URL, headers: [String: String], bodyData: Data) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (field, value) in headers {
        request.setValue(value, forHTTPHeaderField: field)
    }
    request.httpBody = bodyData
    return request
}

/// Delegates provider-body parsing to the engine's shared HTTP policy.
func extractProviderErrorMessage(from data: Data) -> String? {
    STTHTTP.providerErrorMessage(from: data)
}

func httpData(for request: URLRequest, timeout: Duration = .seconds(120), category: LogCategory = .stt) async throws
    -> Data
{
    let endpoint = Redaction.url(request.url?.absoluteString ?? "unknown endpoint")
    let start = Date()
    Log.event(category, .info, "request.attempt endpoint=\(endpoint) policy=engine")
    do {
        let data = try await STTHTTP.sendOnce(request, timeout: timeout, module: .stt)
        Log.event(
            category, .info,
            "request.end endpoint=\(endpoint) outcome=success responseBytes=\(data.count) latencyMs=\(Log.elapsedMs(since: start))"
        )
        return data
    } catch let failure as EngineFailure {
        if let status = failure.httpStatus {
            Log.event(
                category, status == 429 ? .notice : .error,
                "request.end endpoint=\(endpoint) status=\(status) outcome=server latencyMs=\(Log.elapsedMs(since: start))"
            )
        } else {
            Log.event(
                category, .error,
                "request.end endpoint=\(endpoint) outcome=transportError code=\(failure.code) latencyMs=\(Log.elapsedMs(since: start))"
            )
        }
        throw appError(for: failure)
    } catch {
        Log.event(
            category, .error,
            "request.end endpoint=\(endpoint) outcome=failed errorDomain=\((error as NSError).domain) errorCode=\((error as NSError).code) latencyMs=\(Log.elapsedMs(since: start))"
        )
        throw error
    }
}

/// Like `httpData`, but also hands back the response headers (lowercased field names).
///
/// The engine's shared policy returns a body and nothing else, which is enough for every provider
/// call — Hugging Face is the one caller that needs a header, because its tree listing paginates
/// through `Link: <…>; rel="next"` and a truncated first page reads as a repo missing its model
/// files. Kept deliberately small: an ephemeral session per call (same reason as the engine's — a
/// pooled connection can go silently dead after a Wi-Fi/NAT blip), the same `HTTPError` mapping,
/// and no retry, since this is a read-only validation path a user can trigger again.
func httpDataWithHeaders(
    for request: URLRequest, timeout: Duration = .seconds(120), category: LogCategory = .stt
) async throws -> (data: Data, headers: [String: String]) {
    let endpoint = Redaction.url(request.url?.absoluteString ?? "unknown endpoint")
    let start = Date()
    Log.event(category, .info, "request.attempt endpoint=\(endpoint) policy=app-headers")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = TimeInterval(timeout.components.seconds)
    configuration.waitsForConnectivity = false
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let data: Data
    let response: URLResponse
    do {
        (data, response) = try await session.data(for: request)
    } catch let error as URLError where error.code == .timedOut {
        Log.event(category, .error, "request.end endpoint=\(endpoint) outcome=timedOut")
        throw HTTPError.timedOut
    }
    guard let http = response as? HTTPURLResponse else {
        Log.event(category, .error, "request.end endpoint=\(endpoint) outcome=invalidResponse")
        throw HTTPError.invalidResponse
    }
    var headers: [String: String] = [:]
    for (field, value) in http.allHeaderFields {
        guard let field = field as? String, let value = value as? String else { continue }
        headers[field.lowercased()] = value
    }
    guard (200..<300).contains(http.statusCode) else {
        Log.event(
            category, http.statusCode == 429 ? .notice : .error,
            "request.end endpoint=\(endpoint) status=\(http.statusCode) outcome=server latencyMs=\(Log.elapsedMs(since: start))"
        )
        throw HTTPError.server(
            http.statusCode, extractProviderErrorMessage(from: data) ?? "")
    }
    Log.event(
        category, .info,
        "request.end endpoint=\(endpoint) outcome=success responseBytes=\(data.count) latencyMs=\(Log.elapsedMs(since: start))"
    )
    return (data, headers)
}

private func appError(for failure: EngineFailure) -> any Error {
    if let status = failure.httpStatus {
        return HTTPError.server(status, failure.underlying ?? failure.message)
    }
    switch failure.code {
    case "stt-timeout": return HTTPError.timedOut
    case "bad-response": return HTTPError.invalidResponse
    case "network": return URLError(.networkConnectionLost)
    default: return failure
    }
}

/// Decodes `data` as `T`; a `DecodingError` (an HTML captive-portal page or a misconfigured
/// custom endpoint riding a 200 status, for example) is rewrapped as `HTTPError.unexpectedBody`
/// naming `endpoint` and a short sanitized prefix of the body, instead of surfacing Foundation's
/// opaque decode message.
func decodeResponse<T: Decodable>(_ type: T.Type, from data: Data, endpoint: String, category: LogCategory = .stt)
    throws -> T
{
    do {
        return try JSONDecoder().decode(T.self, from: data)
    } catch is DecodingError {
        let body = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = body.isEmpty ? "empty body" : body.truncated(to: 300)
        let redactedEndpoint = Redaction.url(endpoint)
        Log.event(
            category, .notice,
            "request.decode outcome=unexpectedBody endpoint=\(redactedEndpoint) bodyPrefix=\(Redaction.message(prefix))"
        )
        throw HTTPError.unexpectedBody(endpoint: redactedEndpoint, body: Redaction.message(prefix))
    }
}
