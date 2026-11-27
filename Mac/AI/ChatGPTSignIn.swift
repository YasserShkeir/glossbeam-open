import CryptoKit
import Foundation
import Security

/// "Continue with ChatGPT": answering on the reader's own ChatGPT plan.
///
/// This is OpenAI's "ChatGPT plan usage" for open-source and locally hosted apps, a preview, as its
/// documentation stood on 26 November 2026 (developers.openai.com/siwc/token-sharing-open-source).
/// The app is a public client: no secret, PKCE, and a loopback address the browser hands the code to.
/// The first sign-in on a Mac registers the app and is given a client ID, which is kept and reused.
///
/// This file holds the parts that are plain values in, plain values out, so they can be checked
/// without a browser or a network: `Scripts/qa-openai-engine/run.sh`. `ChatGPTAccount` does the rest.
/// The official app leaves all of it out.
enum ChatGPTSignIn {
    static let authorizeEndpoint = "https://auth.openai.com/api/accounts/authorize"
    static let tokenEndpoint = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    static let discovery = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    /// Who the reader is, then leave to use the plan. The last scope is the one that matters:
    /// without it in the answer, a sign-in proves identity and nothing more.
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let planScope = "chatgpt.tokens.use.direct"
    static let firstClientID = "dynamic_agent_client"
    static let callbackPath = "/auth/callback"
    static let manageUsage = URL(string: "https://chatgpt.com/settings/usage")!
    /// The port OpenAI's example uses, then neighbours if something else holds it. Only the port may vary.
    static let ports: [UInt16] = [1455, 1456, 1457, 1458, 1459]

    /// One try at signing in. Everything in it is made fresh and checked when the browser comes back.
    struct Attempt: Equatable {
        var state: String
        var nonce: String
        var verifier: String
        /// The client ID this Mac was given earlier, if any. Nil means this sign-in registers the app.
        var clientID: String?
        var redirectURI: String

        static func fresh(clientID: String?, port: UInt16) -> Attempt {
            Attempt(state: randomToken(), nonce: randomToken(), verifier: randomToken(bytes: 48),
                    clientID: clientID, redirectURI: "http://127.0.0.1:\(port)\(callbackPath)")
        }
    }

    static func randomToken(bytes: Int = 32) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        precondition(status == errSecSuccess)
        return base64url(data)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64url(_ text: String) -> Data? {
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded += "=" }
        return Data(base64Encoded: padded)
    }

    /// PKCE, S256: the SHA-256 of the verifier, base64url, no padding.
    static func challenge(for verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// The address to open in the browser.
    /// - `appName` is sent only when registering; it is what the consent screen calls the app.
    /// - `idTokenHint` is the last ID token for this account, expired or not: it skips the account chooser.
    static func authorizeURL(_ attempt: Attempt, hostID: String, appName: String, idTokenHint: String?) -> URL {
        var items = [
            URLQueryItem(name: "client_id", value: attempt.clientID ?? firstClientID),
            URLQueryItem(name: "ext_agent_host_id", value: hostID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: attempt.redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "resource", value: resource),
            URLQueryItem(name: "state", value: attempt.state),
            URLQueryItem(name: "nonce", value: attempt.nonce),
            URLQueryItem(name: "code_challenge", value: challenge(for: attempt.verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if attempt.clientID == nil {
            items.append(URLQueryItem(name: "agent_name_hint", value: appName))
        } else if let idTokenHint {
            items.append(URLQueryItem(name: "id_token_hint", value: idTokenHint))
        }
        var components = URLComponents(string: authorizeEndpoint)!
        components.queryItems = items
        // URLComponents leaves "+" alone in a query, where a server reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// What the browser brought back. The state is checked before anything else is believed.
    static func readCallback(_ query: [String: String], attempt: Attempt) throws -> (code: String, clientID: String) {
        guard query["state"] == attempt.state else {
            throw EngineError(L("The sign-in did not come back from the page this Mac opened. Try again."))
        }
        if let error = query["error"] {
            throw EngineError(error == "access_denied" ? L("Sign-in was cancelled.") : (query["error_description"] ?? error))
        }
        guard let code = query["code"], !code.isEmpty else {
            throw EngineError(L("The sign-in did not finish. Try again."))
        }
        let clientID: String
        if let known = attempt.clientID {
            // A returning sign-in may leave the ID out. One that names a different app is not ours.
            if let returned = query["client_id"], returned != known {
                throw EngineError(L("The sign-in did not finish. Try again."))
            }
            clientID = known
        } else {
            // Registering: the ID this Mac is given must be there, and is never the placeholder it asked with.
            guard let issued = query["client_id"], !issued.isEmpty, issued != firstClientID else {
                throw EngineError(L("The sign-in did not finish. Try again."))
            }
            clientID = issued
        }
        return (code, clientID)
    }

    static func form(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
    }

    static func exchangeBody(code: String, clientID: String, attempt: Attempt) -> Data {
        form([("grant_type", "authorization_code"), ("client_id", clientID), ("code", code),
              ("code_verifier", attempt.verifier), ("redirect_uri", attempt.redirectURI), ("resource", resource)])
    }

    /// No scope: leaving it out keeps what was granted.
    static func refreshBody(refreshToken: String, clientID: String) -> Data {
        form([("grant_type", "refresh_token"), ("client_id", clientID), ("refresh_token", refreshToken), ("resource", resource)])
    }

    static func revokeBody(refreshToken: String, clientID: String) -> Data {
        form([("token", refreshToken), ("token_type_hint", "refresh_token"), ("client_id", clientID)])
    }

    struct TokenResponse: Decodable {
        var access_token: String
        var refresh_token: String?
        var id_token: String?
        var token_type: String?
        var expires_in: Double?
        var scope: String?
    }

    /// The codes that mean the saved sign-in is gone for good and the reader must sign in again.
    static let signInAgainCodes: Set<String> = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                                                "refresh_token_invalidated", "refresh_token_reused"]

    /// A sentence for the errors the plan route sends. Nil for anything else, which keeps OpenAI's own words.
    static func planMessage(code: String?) -> String? {
        switch code {
        case "subscription_sharing_usage_limit_exceeded":
            return L("Your ChatGPT plan has reached a usage limit. See Manage usage in Glossbeam settings.")
        case "subscription_sharing_user_not_eligible":
            return L("This ChatGPT account cannot use its plan in other apps.")
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
            return L("ChatGPT plan usage is unavailable right now. Try again in a moment.")
        case "subscription_sharing_invalid_user":
            return L("Sign in to ChatGPT again in Glossbeam settings.")
        default:
            return nil
        }
    }
}

/// What is kept for a signed-in ChatGPT account. The client ID belongs with these tokens and no others.
struct ChatGPTCredentials: Codable, Equatable {
    var clientID: String
    var accessToken: String
    var refreshToken: String
    var idToken: String?
    var subject: String?
    var email: String?
    var scopes: String
    var expiresAt: Date

    /// Renewed a little early, so an answer never starts on a token about to lapse.
    func needsRenewal(now: Date = Date()) -> Bool { expiresAt.timeIntervalSince(now) < 300 }

    static func from(_ response: ChatGPTSignIn.TokenResponse, clientID: String, previous: ChatGPTCredentials?, now: Date = Date()) throws -> ChatGPTCredentials {
        let scopes = response.scope ?? previous?.scopes ?? ""
        guard scopes.split(separator: " ").contains(Substring(ChatGPTSignIn.planScope)) else {
            throw EngineError(L("This ChatGPT account cannot use its plan in other apps."))
        }
        // Refresh tokens are replaced on every renewal; the newest is the only one that works.
        guard let refresh = response.refresh_token ?? previous?.refreshToken else {
            throw EngineError(L("The sign-in did not finish. Try again."))
        }
        return ChatGPTCredentials(clientID: clientID, accessToken: response.access_token, refreshToken: refresh,
                                  idToken: response.id_token ?? previous?.idToken, subject: previous?.subject, email: previous?.email,
                                  scopes: scopes, expiresAt: now.addingTimeInterval(response.expires_in ?? 3600))
    }
}

/// Checks an ID token: signed by OpenAI, meant for this app, still valid, and the answer to this attempt.
enum ChatGPTIDToken {
    struct Identity: Equatable {
        var subject: String
        var email: String?
    }

    static func validate(_ token: String, jwks: Data, clientID: String, nonce: String?, now: Date = Date()) throws -> Identity {
        let failed = EngineError(L("The sign-in could not be verified. Try again."))
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let headerData = ChatGPTSignIn.decodeBase64url(parts[0]), let payloadData = ChatGPTSignIn.decodeBase64url(parts[1]),
              let signature = ChatGPTSignIn.decodeBase64url(parts[2]),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let claims = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let algorithm = header["alg"] as? String else { throw failed }

        let keys = ((try? JSONSerialization.jsonObject(with: jwks) as? [String: Any])?["keys"] as? [[String: Any]]) ?? []
        let named = header["kid"] as? String
        let candidates = keys.filter { named == nil || $0["kid"] as? String == named }
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        guard candidates.contains(where: { verify(signed, signature: signature, algorithm: algorithm, key: $0) }) else { throw failed }

        guard claims["iss"] as? String == ChatGPTSignIn.issuer else { throw failed }
        let audience = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard audience.contains(clientID) else { throw failed }
        guard let expiry = claims["exp"] as? Double, expiry > now.timeIntervalSince1970 - 60 else { throw failed }
        if let nonce, claims["nonce"] as? String != nonce { throw failed }
        guard let subject = claims["sub"] as? String, !subject.isEmpty else { throw failed }
        return Identity(subject: subject, email: claims["email"] as? String)
    }

    private static func verify(_ signed: Data, signature: Data, algorithm: String, key: [String: Any]) -> Bool {
        switch (algorithm, key["kty"] as? String) {
        case ("ES256", "EC"):
            guard let x = (key["x"] as? String).flatMap(ChatGPTSignIn.decodeBase64url),
                  let y = (key["y"] as? String).flatMap(ChatGPTSignIn.decodeBase64url),
                  let publicKey = try? P256.Signing.PublicKey(x963Representation: Data([0x04]) + x + y),
                  let ecdsa = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
            return publicKey.isValidSignature(ecdsa, for: signed)
        case ("RS256", "RSA"):
            guard let modulus = (key["n"] as? String).flatMap(ChatGPTSignIn.decodeBase64url),
                  let exponent = (key["e"] as? String).flatMap(ChatGPTSignIn.decodeBase64url) else { return false }
            let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
            guard let publicKey = SecKeyCreateWithData(rsaPublicKey(modulus: modulus, exponent: exponent) as CFData, attributes as CFDictionary, nil) else { return false }
            return SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil)
        default:
            return false
        }
    }

    /// A JWK gives the two numbers of an RSA key; the system wants them as one DER sequence.
    static func rsaPublicKey(modulus: Data, exponent: Data) -> Data {
        func length(_ count: Int) -> [UInt8] {
            if count < 128 { return [UInt8(count)] }
            var bytes: [UInt8] = []
            var rest = count
            while rest > 0 {
                bytes.insert(UInt8(rest & 0xff), at: 0)
                rest >>= 8
            }
            return [0x80 | UInt8(bytes.count)] + bytes
        }
        func integer(_ value: Data) -> [UInt8] {
            var bytes = Array(value.drop { $0 == 0 })
            if bytes.isEmpty { bytes = [0] }
            if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
            return [0x02] + length(bytes.count) + bytes
        }
        let body = integer(modulus) + integer(exponent)
        return Data([0x30] + length(body.count) + body)
    }
}
