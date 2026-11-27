import Foundation

struct EngineMessage: Sendable {
    var role: String
    var text: String
}

struct EngineRequest: Sendable {
    var system: String
    var messages: [EngineMessage]
    var model: String
    var effort: String
    var fast: Bool
    /// "answer" or "animation": the subscription server sizes its limits by it.
    var kind = "answer"
}

enum EngineEvent: Sendable {
    /// The model is reasoning; no visible text yet.
    case thinking
    case text(String)
    /// Throw away what has streamed so far: another model is taking the turn over.
    case reset
    case model(String)
    /// The answer hit the output ceiling.
    case truncated
}

struct EngineError: LocalizedError {
    var message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }

    static func api(type: String?, message: String?, status: Int? = nil) -> EngineError {
        switch (type, status) {
        case ("authentication_error", _), (_, 401):
            return EngineError(L("The API key was rejected. Check it in Glossbeam settings on your Mac."))
        case ("permission_error", _), (_, 403):
            return EngineError(message ?? L("This API key is not allowed to use that model."))
        case ("not_found_error", _), (_, 404):
            return EngineError(message ?? L("That model is not available to this API key."))
        case ("rate_limit_error", _), (_, 429):
            return EngineError(L("Rate limit reached. Give it a moment and try again."))
        case ("overloaded_error", _), (_, 529):
            return EngineError(L("Claude is overloaded right now. Try again in a moment."))
        default:
            return EngineError(message ?? status.map { L("Anthropic's service had a problem (error \($0)). Try again in a minute.") } ?? L("The request failed. Try again in a minute."))
        }
    }
}

protocol AnswerEngine: Sendable {
    func stream(_ request: EngineRequest) -> AsyncThrowingStream<EngineEvent, Error>
}

struct ModelChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let note: String
}

enum ModelCatalog {
    /// The two models a person can choose between.
    static let all = [
        ModelChoice(id: "claude-opus-5-5", name: "Opus 5.5", note: L("Most thorough")),
        ModelChoice(id: "claude-sonnet-5-5", name: "Sonnet 5.5", note: L("Quicker")),
    ]

    /// Sonnet 5.5 for everyone (Yasser, 27 November 2026): quicker, and about twice the answers per credit.
    static let defaultID = "claude-sonnet-5-5"

    static func isOffered(_ id: String) -> Bool {
        all.contains { $0.id == id }
    }

    static func name(_ id: String) -> String {
        all.first { $0.id == id }?.name ?? id
    }


    /// Both models can fall back to another model if a safety classifier
    /// declines the request.
    static func supportsFallbacks(_ id: String) -> Bool { true }

    static func supportsFastMode(_ id: String) -> Bool {
        id == "claude-opus-5-5"
    }
}

/// Turns Messages API stream events into engine events. Kept apart from the
/// engine that reads them off the network, so another reader of the same events can share it.
struct StreamEventParser {
    private var sawText = false

    mutating func consume(_ event: [String: Any]) throws -> [EngineEvent] {
        guard let type = event["type"] as? String else { return [] }
        switch type {
        case "message_start":
            if let model = (event["message"] as? [String: Any])?["model"] as? String {
                return [.model(model)]
            }
            return []

        case "content_block_start":
            let block = event["content_block"] as? [String: Any]
            switch block?["type"] as? String {
            case "thinking":
                return sawText ? [] : [.thinking]
            case "fallback":
                // The first model declined part-way; the fallback model starts over.
                sawText = false
                var events: [EngineEvent] = [.reset]
                if let to = (block?["to"] as? [String: Any])?["model"] as? String {
                    events.append(.model(to))
                }
                return events
            default:
                return []
            }

        case "content_block_delta":
            let delta = event["delta"] as? [String: Any]
            if delta?["type"] as? String == "text_delta",
               let text = delta?["text"] as? String, !text.isEmpty {
                sawText = true
                return [.text(text)]
            }
            return []

        case "message_delta":
            let delta = event["delta"] as? [String: Any]
            switch delta?["stop_reason"] as? String {
            case "refusal":
                // The category in stop_details ("cyber", "bio"…) means nothing to the reader, so it is not shown.
                throw EngineError(L("Claude declined this one."))
            case "max_tokens":
                return [.truncated]
            default:
                return []
            }

        case "error":
            let error = event["error"] as? [String: Any]
            throw EngineError.api(type: error?["type"] as? String, message: error?["message"] as? String)

        default:
            return []
        }
    }
}

/// Selected text and credentials must stay on the API origin that received the request.
final class APIOriginRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = APIOriginRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let origin = task.originalRequest?.url, let destination = request.url,
              origin.scheme == destination.scheme, origin.host == destination.host,
              origin.port == destination.port else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
