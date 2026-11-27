import Foundation

/// The OpenAI models offered with the reader's own OpenAI key. Two, as with Claude:
/// the flagship for the most thorough answer, and the everyday one, which is quicker.
/// Names and effort levels are from OpenAI's models page, read on 26 November 2026.
enum OpenAICatalog {
    static let all = [
        ModelChoice(id: "gpt-6.2-astra", name: "GPT-6.2 Astra", note: L("Most thorough")),
        ModelChoice(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", note: L("Quicker")),
    ]

    static let defaultID = "gpt-6.2-sol"

    static func isOffered(_ id: String) -> Bool {
        all.contains { $0.id == id }
    }

    static func name(_ id: String) -> String {
        all.first { $0.id == id }?.name ?? id
    }

    /// Both models take low to max and reject "none"; anything else falls back to the API's default.
    static func effort(_ wanted: String) -> String {
        ["low", "medium", "high", "xhigh", "max"].contains(wanted) ? wanted : "medium"
    }
}

/// Streams answers from OpenAI's Responses API with the reader's own credential:
/// an API key today, and the same request works with a "Sign in with ChatGPT" access token.
///
/// The official app answers with Claude only and says so, so this is left out of it: the open
/// edition and personal builds compile it in.
struct OpenAIEngine: AnswerEngine {
    /// Asked for at the start of every answer: a key never changes, a ChatGPT sign-in is renewed first when it is about to lapse.
    let credential: @Sendable () async throws -> String

    init(apiKey: String) {
        credential = { apiKey }
    }

    init(credential: @escaping @Sendable () async throws -> String) {
        self.credential = credential
    }

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<EngineEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try makeRequest(request, credential: try await credential())
                    let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest, delegate: APIOriginRedirects.shared)
                    guard let http = response as? HTTPURLResponse else {
                        throw EngineError(L("The request failed. Try again in a minute."))
                    }
                    guard http.statusCode == 200 else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 65_536 { break }
                        }
                        throw Self.failure(body: body, status: http.statusCode)
                    }

                    var parser = OpenAIStreamParser()
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        for parsed in try parser.consume(event) {
                            continuation.yield(parsed)
                        }
                    }
                    // OpenAI counts an answer as given only once it says so. A stream that just ends was cut off.
                    guard parser.finished else {
                        throw EngineError(L("The answer stopped before it finished. Try again."))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The request, as plain values so a test can read it.
    ///
    /// `store` is off: nothing is kept on OpenAI's side to fetch later. There is no output ceiling,
    /// temperature or saved conversation, which the "Sign in with ChatGPT" route refuses; the whole
    /// conversation travels in `input` each time.
    static func body(for request: EngineRequest) -> [String: Any] {
        [
            "model": request.model,
            "instructions": request.system,
            "input": request.messages.map { ["role": $0.role == "assistant" ? "assistant" : "user", "content": $0.text] },
            "stream": true,
            "store": false,
            "reasoning": ["effort": OpenAICatalog.effort(request.effort)],
        ]
    }

    private func makeRequest(_ request: EngineRequest, credential: String) throws -> URLRequest {
        var urlRequest = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 120
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: Self.body(for: request))
        return urlRequest
    }

    /// An error body is `{"error": {message, type, code}}`; the sign-in route can answer `{"detail": "…"}`.
    static func failure(body: Data, status: Int) -> EngineError {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        return failure(code: error?["code"] as? String, message: (error?["message"] as? String) ?? (json?["detail"] as? String), status: status)
    }

    static func failure(code: String?, message: String?, status: Int?) -> EngineError {
        // The ChatGPT-plan route has its own reasons to say no; each gets a sentence that says what to do.
        if let plan = ChatGPTSignIn.planMessage(code: code) { return EngineError(plan) }
        // Out of credit or over a spending limit also arrives as 429, and waiting does not fix it:
        // OpenAI's own sentence says which it is.
        let waitingHelps = code == nil || code == "rate_limit_exceeded" || code == "slow_down"
        switch (code, status) {
        case ("invalid_api_key", _), (_, 401):
            return EngineError(L("The API key was rejected. Check it in Glossbeam settings on your Mac."))
        case (_, 429) where waitingHelps:
            return EngineError(L("Rate limit reached. Give it a moment and try again."))
        default:
            return EngineError(message ?? status.map { L("OpenAI's service had a problem (error \($0)). Try again in a minute.") } ?? L("The request failed. Try again in a minute."))
        }
    }
}

/// Turns Responses API stream events into engine events.
struct OpenAIStreamParser {
    /// The API said the answer is complete (or stopped it for a stated reason).
    private(set) var finished = false

    mutating func consume(_ event: [String: Any]) throws -> [EngineEvent] {
        guard let type = event["type"] as? String else { return [] }
        let response = event["response"] as? [String: Any]
        switch type {
        case "response.created":
            // Reasoning comes first and shows nothing, so the card says it is thinking until text arrives.
            var events: [EngineEvent] = []
            if let model = response?["model"] as? String { events.append(.model(model)) }
            events.append(.thinking)
            return events

        case "response.output_text.delta", "response.refusal.delta":
            // A refusal is the model's own sentence saying no; the reader should see it.
            guard let text = event["delta"] as? String, !text.isEmpty else { return [] }
            return [.text(text)]

        case "response.completed":
            finished = true
            return []

        case "response.incomplete":
            finished = true
            let reason = (response?["incomplete_details"] as? [String: Any])?["reason"] as? String
            if reason == "content_filter" { throw EngineError(L("The model declined this one.")) }
            return [.truncated]

        case "response.failed":
            let error = response?["error"] as? [String: Any]
            throw OpenAIEngine.failure(code: error?["code"] as? String, message: error?["message"] as? String, status: nil)

        case "error":
            throw OpenAIEngine.failure(code: event["code"] as? String, message: event["message"] as? String, status: nil)

        default:
            return []
        }
    }
}
