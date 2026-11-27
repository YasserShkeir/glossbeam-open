import Foundation

/// Streams answers straight from the Claude API with the user's own key.
struct AnthropicEngine: AnswerEngine {
    let apiKey: String

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<EngineEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try makeRequest(request)
                    let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest, delegate: APIOriginRedirects.shared)
                    guard let http = response as? HTTPURLResponse else {
                        throw EngineError(L("No response from the Claude API."))
                    }
                    guard http.statusCode == 200 else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 65_536 { break }
                        }
                        let error = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any]
                        throw EngineError.api(type: error?["type"] as? String,
                                              message: error?["message"] as? String,
                                              status: http.statusCode)
                    }

                    var parser = StreamEventParser()
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        for parsed in try parser.consume(event) {
                            continuation.yield(parsed)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func makeRequest(_ request: EngineRequest) throws -> URLRequest {
        var body: [String: Any] = [
            "model": request.model,
            "max_tokens": 64_000,
            "stream": true,
            "system": request.system,
            "messages": request.messages.map { ["role": $0.role, "content": $0.text] },
            // Thinking stays adaptive (the default); effort sets how deep it goes.
            "output_config": ["effort": request.effort],
        ]

        var urlRequest = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 120
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")

        // If a safety classifier declines the request, let the API re-run it on
        // the model Anthropic recommends for that category instead of failing.
        if ModelCatalog.supportsFallbacks(request.model) {
            body["fallbacks"] = "default"
            urlRequest.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        if request.fast, ModelCatalog.supportsFastMode(request.model) {
            body["speed"] = "fast"
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }
}
