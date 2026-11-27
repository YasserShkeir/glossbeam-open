import AppKit
import Foundation
import Network

/// The reader's ChatGPT sign-in on this Mac: opening the browser, catching what it brings back,
/// keeping the tokens in the Keychain, renewing them, and asking which models the plan offers.
/// The rules it follows are written out in `ChatGPTSignIn`.
@MainActor
final class ChatGPTAccount: ObservableObject {
    @Published private(set) var credentials: ChatGPTCredentials?
    @Published private(set) var signingIn = false
    /// Something to tell the reader about the last sign-in or sign-out.
    @Published var notice: String?
    /// What the plan can answer with, in the order OpenAI lists them.
    @Published private(set) var models: [ModelChoice] = []
    /// Set once, after the first successful sign-in: the reader is told their plan is now in use.
    @Published var welcome = false

    var isSignedIn: Bool { credentials != nil }

    private static let credentialsItem = "chatgpt-credentials"
    /// The client ID this Mac was given. It outlives a sign-out: signing in again reuses the registration.
    private static let clientItem = "chatgpt-client-id"
    private let defaults = UserDefaults.standard
    private var listener: NWListener?
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var timeout: Task<Void, Never>?
    private var renewal: Task<ChatGPTCredentials, Error>?

    /// The saved sign-in is gone for good: OpenAI will not renew it.
    private struct Lapsed: Error {}

    /// Lets a callback that may fire several times answer only once.
    private final class Once: @unchecked Sendable {
        private var taken = false
        private let lock = NSLock()
        func take() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }
    }

    /// Stable for this Mac and not a secret: OpenAI ties the registration to it.
    private var hostID: String {
        if let saved = defaults.string(forKey: "chatGPTHostID") { return saved }
        let made = "urn:uuid:" + UUID().uuidString.lowercased()
        defaults.set(made, forKey: "chatGPTHostID")
        return made
    }

    /// Reads what an earlier run saved. Kept out of `init` so a build that never offers ChatGPT never opens the Keychain for it.
    func load() {
        if let text = Keychain.get(Self.credentialsItem), let data = text.data(using: .utf8),
           let saved = try? JSONDecoder().decode(ChatGPTCredentials.self, from: data) {
            credentials = saved
        }
        if let cached = defaults.array(forKey: "chatGPTModels") as? [[String]] {
            models = cached.compactMap { $0.count == 2 ? ModelChoice(id: $0[0], name: $0[1], note: "") : nil }
        }
    }

    private func store(_ fresh: ChatGPTCredentials?) {
        credentials = fresh
        let text = fresh.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        Keychain.set(text, for: Self.credentialsItem)
    }

    // MARK: - Signing in

    func signIn() {
        guard !signingIn else { return }
        signingIn = true
        notice = nil
        Task {
            do {
                let port = try await startListening()
                let attempt = ChatGPTSignIn.Attempt.fresh(clientID: Keychain.get(Self.clientItem), port: port)
                NSWorkspace.shared.open(ChatGPTSignIn.authorizeURL(attempt, hostID: hostID, appName: "Glossbeam", idTokenHint: nil))
                let query = try await callback(within: 300)
                let (code, clientID) = try ChatGPTSignIn.readCallback(query, attempt: attempt)
                let response = try await Self.tokens(ChatGPTSignIn.exchangeBody(code: code, clientID: clientID, attempt: attempt))
                var fresh = try ChatGPTCredentials.from(response, clientID: clientID, previous: nil)
                if let idToken = response.id_token {
                    let identity = try ChatGPTIDToken.validate(idToken, jwks: try await Self.signingKeys(), clientID: clientID, nonce: attempt.nonce)
                    fresh.subject = identity.subject
                    fresh.email = identity.email
                }
                Keychain.set(clientID, for: Self.clientItem)
                store(fresh)
                if !defaults.bool(forKey: "chatGPTWelcomed") {
                    defaults.set(true, forKey: "chatGPTWelcomed")
                    welcome = true
                }
                await loadModels()
            } catch is Lapsed {
                notice = L("The sign-in did not finish. Try again.")
            } catch {
                notice = error.localizedDescription
            }
            stopListening()
            signingIn = false
        }
    }

    /// The reader gave up on the browser.
    func cancelSignIn() {
        finish(.failure(EngineError(L("Sign-in was cancelled."))))
    }

    private func startListening() async throws -> UInt16 {
        for port in ChatGPTSignIn.ports {
            let parameters = NWParameters.tcp
            // The loopback address only: nothing outside this Mac can reach the listener.
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
            parameters.allowLocalEndpointReuse = true
            guard let made = try? NWListener(using: parameters) else { continue }
            made.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.serve(connection) }
            }
            let ready: Bool = await withCheckedContinuation { continuation in
                // The listener reports on the main queue; the first verdict is the answer.
                let once = Once()
                made.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if once.take() { continuation.resume(returning: true) }
                    case .failed, .cancelled: if once.take() { continuation.resume(returning: false) }
                    default: break
                    }
                }
                made.start(queue: .main)
            }
            if ready {
                listener = made
                return port
            }
            made.cancel()
        }
        throw EngineError(L("Glossbeam could not listen for the sign-in on this Mac. Close other sign-in windows and try again."))
    }

    private func stopListening() {
        listener?.cancel()
        listener = nil
    }

    private func callback(within seconds: Double) async throws -> [String: String] {
        // Kept, so the end of this attempt (or the start of the next) cancels it: an old timer never ends a new sign-in.
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish(.failure(EngineError(L("Sign-in took too long. Try again."))))
        }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }

    /// Whoever gets here first decides; later calls find nothing waiting.
    private func finish(_ result: Result<[String: String], Error>) {
        guard let continuation = waiting else { return }
        waiting = nil
        timeout?.cancel()
        timeout = nil
        continuation.resume(with: result)
    }

    /// One request from the browser: the redirect, answered with a page that says to come back.
    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated {
                let line = data.flatMap { String(data: $0, encoding: .utf8) }?.components(separatedBy: "\r\n").first ?? ""
                let target = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let components = URLComponents(string: "http://127.0.0.1" + target)
                let isCallback = components?.path == ChatGPTSignIn.callbackPath
                var query: [String: String] = [:]
                for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
                let succeeded = isCallback && query["code"] != nil
                let sentence = succeeded ? L("You can close this tab and go back to Glossbeam.")
                                         : L("Sign-in did not finish. Go back to Glossbeam and try again.")
                let page = "<!doctype html><meta charset=\"utf-8\"><title>Glossbeam</title>"
                    + "<body style=\"font: 17px -apple-system, sans-serif; margin: 18vh auto; max-width: 28em; text-align: center\">\(sentence)</body>"
                let head = "HTTP/1.1 \(isCallback ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\n"
                    + "Content-Length: \(page.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + page).utf8), completion: .contentProcessed { _ in connection.cancel() })
                if isCallback { self?.finish(.success(query)) }
            }
        }
    }

    // MARK: - Tokens

    /// A token good for the next request, renewed first if it is about to lapse. One renewal at a time:
    /// each one replaces the refresh token, so two at once would spend the same token twice.
    func token() async throws -> String {
        guard let saved = credentials else { throw EngineError(L("Sign in to ChatGPT in Glossbeam settings.")) }
        guard saved.needsRenewal() else { return saved.accessToken }
        let task = renewal ?? Task {
            let response = try await Self.tokens(ChatGPTSignIn.refreshBody(refreshToken: saved.refreshToken, clientID: saved.clientID))
            return try ChatGPTCredentials.from(response, clientID: saved.clientID, previous: saved)
        }
        renewal = task
        do {
            let fresh = try await task.value
            renewal = nil
            store(fresh)
            return fresh.accessToken
        } catch is Lapsed {
            renewal = nil
            // Thirty days unused, or signed out elsewhere. Only now are the tokens dropped; a network
            // failure leaves them alone.
            store(nil)
            throw EngineError(L("Sign in to ChatGPT again in Glossbeam settings."))
        } catch {
            renewal = nil
            throw error
        }
    }

    private static func tokens(_ body: Data) async throws -> ChatGPTSignIn.TokenResponse {
        var request = URLRequest(url: ChatGPTSignIn.tokenEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request, delegate: APIOriginRedirects.shared)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            // OAuth says `{"error": "invalid_grant", "error_description": "…"}`; the API's own shape is an object.
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let nested = json?["error"] as? [String: Any]
            let code = (json?["error"] as? String) ?? (nested?["code"] as? String)
            if let code, ChatGPTSignIn.signInAgainCodes.contains(code) { throw Lapsed() }
            let said = (json?["error_description"] as? String) ?? (nested?["message"] as? String) ?? code
            throw EngineError(said ?? L("The sign-in did not finish. Try again."))
        }
        guard let decoded = try? JSONDecoder().decode(ChatGPTSignIn.TokenResponse.self, from: data) else {
            throw EngineError(L("The sign-in did not finish. Try again."))
        }
        return decoded
    }

    private static func discovery() async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: ChatGPTSignIn.discovery)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// openai.com itself or one of its subdomains; a look-alike such as "evilopenai.com" is not.
    static func isOpenAI(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "openai.com" || host.hasSuffix(".openai.com")
    }

    /// The keys OpenAI signs ID tokens with, from the address its discovery document names.
    private static func signingKeys() async throws -> Data {
        guard let address = try await discovery()["jwks_uri"] as? String, let url = URL(string: address),
              url.scheme == "https", Self.isOpenAI(url.host) else {
            throw EngineError(L("The sign-in could not be verified. Try again."))
        }
        return try await URLSession.shared.data(from: url).0
    }

    // MARK: - Models

    /// Asks which models this plan may use. Keeps the last list when the question cannot be asked.
    func loadModels() async {
        guard let token = try? await token() else { return }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request, delegate: APIOriginRedirects.shared),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        let listed = Self.readModels(data)
        guard !listed.isEmpty else { return }
        models = listed
        defaults.set(listed.map { [$0.id, $0.name] }, forKey: "chatGPTModels")
    }

    /// The plan route answers `{"models": [{slug, display_name, visibility}]}`; the ones to offer say "list".
    nonisolated static func readModels(_ data: Data) -> [ModelChoice] {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((json?["models"] as? [[String: Any]]) ?? []).compactMap { entry in
            guard entry["visibility"] as? String == "list", let slug = entry["slug"] as? String, !slug.isEmpty else { return nil }
            return ModelChoice(id: slug, name: (entry["display_name"] as? String) ?? slug, note: "")
        }
    }

    // MARK: - Signing out

    /// Tells OpenAI the refresh token is finished with, then forgets the tokens. The registration and
    /// the host ID stay, so signing in again is the same app on the same Mac.
    func signOut() {
        guard let saved = credentials else { return }
        store(nil)
        models = []
        defaults.removeObject(forKey: "chatGPTModels")
        notice = nil
        Task {
            var confirmed = false
            for wait in [0.0, 2.0, 6.0] where !confirmed {
                try? await Task.sleep(for: .seconds(wait))
                guard let address = try? await Self.discovery()["revocation_endpoint"] as? String, let url = URL(string: address),
                      url.scheme == "https", Self.isOpenAI(url.host) else { continue }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 20
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = ChatGPTSignIn.revokeBody(refreshToken: saved.refreshToken, clientID: saved.clientID)
                if let (_, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 {
                    confirmed = true
                }
            }
            if !confirmed, credentials == nil {
                notice = L("Signed out on this Mac. OpenAI did not confirm it; you can also disconnect Glossbeam in ChatGPT's settings.")
            }
        }
    }
}
