// Checks the OpenAI engine without calling OpenAI: the request it would send, and what it makes of a stream.
//
//     Scripts/qa-openai-engine/run.sh
//
// The events below use the type names and fields in OpenAI's Responses API reference and streaming
// guide (read 26 November 2026). `response.refusal.delta` was not confirmed there; it is handled the
// same way as text, and tested so a change is noticed. A live answer needs a real key, in the app.
import CryptoKit
import Foundation
import Security

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "PASS  " : "FAIL  ") + name + (ok || detail.isEmpty ? "" : "   " + detail))
    if !ok { failures += 1 }
}

func run(_ lines: [String]) -> (events: [String], error: String?, finished: Bool) {
    var parser = OpenAIStreamParser()
    var events: [String] = []
    do {
        for line in lines {
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            for event in try parser.consume(object) {
                switch event {
                case .thinking: events.append("thinking")
                case .text(let text): events.append("text:" + text)
                case .reset: events.append("reset")
                case .model(let model): events.append("model:" + model)
                case .truncated: events.append("truncated")
                }
            }
        }
        return (events, nil, parser.finished)
    } catch {
        return (events, error.localizedDescription, parser.finished)
    }
}

// 1. The request
let request = EngineRequest(system: "You are Glossbeam.",
                            messages: [EngineMessage(role: "user", text: "What is a closure?"),
                                       EngineMessage(role: "assistant", text: "A function with its scope."),
                                       EngineMessage(role: "user", text: "Shorter.")],
                            model: "gpt-6.2-sol", effort: "low", fast: true)
let body = OpenAIEngine.body(for: request)
check("request names the model", body["model"] as? String == "gpt-6.2-sol")
check("the system prompt travels as instructions", body["instructions"] as? String == "You are Glossbeam.")
let input = body["input"] as? [[String: String]] ?? []
check("the conversation is an array, in order, with roles", input.map { $0["role"] ?? "" } == ["user", "assistant", "user"] && input.last?["content"] == "Shorter.")
check("streaming on, nothing stored at OpenAI", body["stream"] as? Bool == true && body["store"] as? Bool == false)
check("effort passed through", (body["reasoning"] as? [String: String])?["effort"] == "low")
let refused = ["max_output_tokens", "temperature", "top_p", "previous_response_id", "metadata", "user", "truncation"]
check("no field the ChatGPT-plan route refuses", refused.allSatisfy { body[$0] == nil }, "\(body.keys.sorted())")
check("an effort these models reject falls back to medium", OpenAICatalog.effort("none") == "medium" && OpenAICatalog.effort("minimal") == "medium" && OpenAICatalog.effort("max") == "max")
check("the default model is one of those offered", OpenAICatalog.isOffered(OpenAICatalog.defaultID) && OpenAICatalog.all.count == 2)

// 2. A normal answer
var result = run([
    #"{"type":"response.created","response":{"id":"resp_1","model":"gpt-6.2-sol","status":"in_progress"}}"#,
    #"{"type":"response.output_item.added","output_index":0,"item":{"type":"reasoning"}}"#,
    #"{"type":"response.output_text.delta","delta":"A closure "}"#,
    #"{"type":"response.output_text.delta","delta":"keeps its scope."}"#,
    #"{"type":"response.output_text.delta","delta":""}"#,
    #"{"type":"response.completed","response":{"id":"resp_1","status":"completed"}}"#,
])
check("a normal answer: model, thinking, then the text in order",
      result.events == ["model:gpt-6.2-sol", "thinking", "text:A closure ", "text:keeps its scope."] && result.error == nil, "\(result.events)")
check("a normal answer counts as finished", result.finished)

// 3. A stream that just ends
result = run([#"{"type":"response.created","response":{"model":"gpt-6.2-sol"}}"#, #"{"type":"response.output_text.delta","delta":"Half an ans"}"#])
check("a stream that stops without a completion is not finished", !result.finished && result.error == nil)

// 4. Cut off at the output ceiling
result = run([#"{"type":"response.output_text.delta","delta":"Long…"}"#,
              #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"}}}"#])
check("hitting the ceiling is reported as truncated", result.events.last == "truncated" && result.finished && result.error == nil, "\(result.events)")

// 5. Stopped by the content filter
result = run([#"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"content_filter"}}}"#])
check("a content-filter stop is an error the reader sees", result.error == "The model declined this one.", result.error ?? "no error")

// 6. A refusal in the model's own words
result = run([#"{"type":"response.refusal.delta","delta":"I can't help with that."}"#, #"{"type":"response.completed","response":{}}"#])
check("a refusal is shown as text", result.events == ["text:I can't help with that."], "\(result.events)")

// 7. Failures
result = run([#"{"type":"response.failed","response":{"error":{"code":"server_error","message":"The server had an error."}}}"#])
check("a failed response carries OpenAI's sentence", result.error == "The server had an error.", result.error ?? "no error")
result = run([#"{"type":"error","code":"rate_limit_exceeded","message":"Rate limit reached for requests"}"#])
check("a stream error carries OpenAI's sentence", result.error == "Rate limit reached for requests", result.error ?? "no error")
result = run([#"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"ChatGPT plan usage limit reached."}}}"#])
check("a plan limit that arrives mid-stream is reported, in the app's own words",
      result.error == "Your ChatGPT plan has reached a usage limit. See Manage usage in Glossbeam settings.", result.error ?? "no error")

// 8. Refusals before the stream starts
func refusal(_ json: String, _ status: Int) -> String { OpenAIEngine.failure(body: Data(json.utf8), status: status).localizedDescription }
check("401: the key was rejected", refusal(#"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}"#, 401)
        == "The API key was rejected. Check it in Glossbeam settings on your Mac.")
check("429 rate limit: wait and retry", refusal(#"{"error":{"message":"Rate limit reached for requests","type":"rate_limit_error","code":"rate_limit_exceeded"}}"#, 429)
        == "Rate limit reached. Give it a moment and try again.")
check("429 out of credit: OpenAI's own sentence, not 'wait'", refusal(#"{"error":{"message":"You exceeded your current quota.","type":"insufficient_quota","code":"insufficient_quota"}}"#, 429)
        == "You exceeded your current quota.")
check("the sign-in route's plain 'detail' body is read", refusal(#"{"detail":"Region not supported"}"#, 403) == "Region not supported")
check("an unreadable body still says what happened", refusal("<html>", 502) == "OpenAI's service had a problem (error 502). Try again in a minute.")


// ---------------------------------------------------------------------------------------------
// Continue with ChatGPT: the parts of the sign-in that are plain values in, plain values out.
// The names and rules are from OpenAI's "ChatGPT plan usage" pages, read 26 November 2026.

func threw(_ work: () throws -> Void) -> Bool { do { try work(); return false } catch { return true } }
func query(_ url: URL) -> [String: String] {
    var found: [String: String] = [:]
    for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { found[item.name] = item.value ?? "" }
    return found
}

// 9. PKCE, with the example from RFC 7636
check("PKCE challenge matches the standard's worked example",
      ChatGPTSignIn.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
let first = ChatGPTSignIn.Attempt.fresh(clientID: nil, port: 1455)
let second = ChatGPTSignIn.Attempt.fresh(clientID: nil, port: 1455)
check("every attempt has its own state, nonce and verifier", first.state != second.state && first.nonce != second.nonce && first.verifier != second.verifier && first.verifier.count >= 43)

// 10. The address the browser opens
var asked = query(ChatGPTSignIn.authorizeURL(first, hostID: "urn:uuid:11111111-2222-3333-4444-555555555555", appName: "Glossbeam", idTokenHint: nil))
check("first sign-in registers: placeholder client, the app's name, this Mac's host ID",
      asked["client_id"] == "dynamic_agent_client" && asked["agent_name_hint"] == "Glossbeam" && asked["ext_agent_host_id"] == "urn:uuid:11111111-2222-3333-4444-555555555555" && asked["id_token_hint"] == nil)
check("it asks for a code, with PKCE S256, state and nonce",
      asked["response_type"] == "code" && asked["code_challenge_method"] == "S256" && asked["code_challenge"] == ChatGPTSignIn.challenge(for: first.verifier)
        && asked["state"] == first.state && asked["nonce"] == first.nonce)
check("it comes back to the loopback address, never 'localhost'", asked["redirect_uri"] == "http://127.0.0.1:1455/auth/callback")
check("it asks for identity and for plan usage, on the API's address",
      asked["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct" && asked["resource"] == "https://api.openai.com/v1")
let returning = ChatGPTSignIn.Attempt.fresh(clientID: "oaiapp_abc", port: 1457)
asked = query(ChatGPTSignIn.authorizeURL(returning, hostID: "urn:uuid:x", appName: "Glossbeam", idTokenHint: "old.id.token"))
check("a later sign-in reuses the issued client and does not send the name again",
      asked["client_id"] == "oaiapp_abc" && asked["agent_name_hint"] == nil && asked["id_token_hint"] == "old.id.token" && asked["redirect_uri"] == "http://127.0.0.1:1457/auth/callback")

// 11. What the browser brings back
let good = try? ChatGPTSignIn.readCallback(["code": "c1", "state": first.state, "client_id": "oaiapp_new"], attempt: first)
check("registration: the code and the issued client ID are taken", good?.code == "c1" && good?.clientID == "oaiapp_new")
check("a reply with the wrong state is refused", threw { _ = try ChatGPTSignIn.readCallback(["code": "c1", "state": "other", "client_id": "oaiapp_new"], attempt: first) })
check("a cancelled sign-in is refused", threw { _ = try ChatGPTSignIn.readCallback(["error": "access_denied", "state": first.state], attempt: first) })
check("registration with no issued client ID is refused", threw { _ = try ChatGPTSignIn.readCallback(["code": "c1", "state": first.state], attempt: first) })
check("the placeholder is never saved as the client ID", threw { _ = try ChatGPTSignIn.readCallback(["code": "c1", "state": first.state, "client_id": "dynamic_agent_client"], attempt: first) })
let back = try? ChatGPTSignIn.readCallback(["code": "c2", "state": returning.state], attempt: returning)
check("a later sign-in may leave the client ID out", back?.clientID == "oaiapp_abc")
check("a later sign-in naming another client is refused", threw { _ = try ChatGPTSignIn.readCallback(["code": "c2", "state": returning.state, "client_id": "oaiapp_other"], attempt: returning) })

// 12. What is sent to the token address
func fields(_ body: Data) -> [String: String] {
    var found: [String: String] = [:]
    for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        found[parts[0]] = parts.count > 1 ? (parts[1].removingPercentEncoding ?? "") : ""
    }
    return found
}
var sent = fields(ChatGPTSignIn.exchangeBody(code: "c 1+", clientID: "oaiapp_new", attempt: first))
check("the code is exchanged with the verifier, the same address and the resource, and no secret",
      sent["grant_type"] == "authorization_code" && sent["code"] == "c 1+" && sent["code_verifier"] == first.verifier && sent["client_id"] == "oaiapp_new"
        && sent["redirect_uri"] == first.redirectURI && sent["resource"] == "https://api.openai.com/v1" && sent["client_secret"] == nil)
sent = fields(ChatGPTSignIn.refreshBody(refreshToken: "r1", clientID: "oaiapp_new"))
check("a renewal sends the refresh token and no scope", sent["grant_type"] == "refresh_token" && sent["refresh_token"] == "r1" && sent["client_id"] == "oaiapp_new" && sent["scope"] == nil && sent["resource"] == "https://api.openai.com/v1")
sent = fields(ChatGPTSignIn.revokeBody(refreshToken: "r1", clientID: "oaiapp_new"))
check("signing out revokes the refresh token", sent["token"] == "r1" && sent["token_type_hint"] == "refresh_token" && sent["client_id"] == "oaiapp_new")

// 13. Keeping the tokens
let now = Date(timeIntervalSince1970: 1_800_000_000)
func answer(_ json: String) -> ChatGPTSignIn.TokenResponse { try! JSONDecoder().decode(ChatGPTSignIn.TokenResponse.self, from: Data(json.utf8)) }
let granted = try? ChatGPTCredentials.from(answer(#"{"access_token":"a1","refresh_token":"r1","id_token":"i1","token_type":"Bearer","expires_in":3600,"scope":"openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"}"#), clientID: "oaiapp_new", previous: nil, now: now)
check("a full answer is kept, good for an hour", granted?.accessToken == "a1" && granted?.refreshToken == "r1" && granted?.expiresAt == now.addingTimeInterval(3600))
check("a sign-in without leave to use the plan is refused",
      threw { _ = try ChatGPTCredentials.from(answer(#"{"access_token":"a1","refresh_token":"r1","scope":"openid profile email"}"#), clientID: "oaiapp_new", previous: nil, now: now) })
var kept = granted!
kept.email = "reader@example.com"; kept.subject = "user-1"
let renewed = try? ChatGPTCredentials.from(answer(#"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#), clientID: "oaiapp_new", previous: kept, now: now.addingTimeInterval(3400))
check("a renewal takes the new refresh token and keeps who it is", renewed?.accessToken == "a2" && renewed?.refreshToken == "r2" && renewed?.email == "reader@example.com" && renewed?.idToken == "i1")
check("a token is renewed five minutes before it lapses, not before", granted!.needsRenewal(now: now.addingTimeInterval(3301)) && !granted!.needsRenewal(now: now.addingTimeInterval(3000)))

// 14. The ID token: signed by the issuer, for this app, in date, and the answer to this attempt
func jwt(_ header: [String: Any], _ claims: [String: Any], sign: (Data) -> Data) -> String {
    let head = ChatGPTSignIn.base64url(try! JSONSerialization.data(withJSONObject: header))
    let body = ChatGPTSignIn.base64url(try! JSONSerialization.data(withJSONObject: claims))
    return head + "." + body + "." + ChatGPTSignIn.base64url(sign(Data((head + "." + body).utf8)))
}
let claims: [String: Any] = ["iss": "https://auth.openai.com", "aud": "oaiapp_new", "sub": "user-1", "email": "reader@example.com",
                             "nonce": first.nonce, "exp": now.timeIntervalSince1970 + 600]
let ecKey = P256.Signing.PrivateKey()
let point = ecKey.publicKey.x963Representation
let ecKeys = try! JSONSerialization.data(withJSONObject: ["keys": [["kty": "EC", "crv": "P-256", "kid": "k1",
    "x": ChatGPTSignIn.base64url(point.subdata(in: 1..<33)), "y": ChatGPTSignIn.base64url(point.subdata(in: 33..<65))]]])
let ecSign: (Data) -> Data = { try! ecKey.signature(for: $0).rawRepresentation }
var token = jwt(["alg": "ES256", "kid": "k1"], claims, sign: ecSign)
let identity = try? ChatGPTIDToken.validate(token, jwks: ecKeys, clientID: "oaiapp_new", nonce: first.nonce, now: now)
check("a properly signed ID token gives the account (ES256)", identity?.subject == "user-1" && identity?.email == "reader@example.com")
check("meant for another app: refused", threw { _ = try ChatGPTIDToken.validate(token, jwks: ecKeys, clientID: "oaiapp_other", nonce: first.nonce, now: now) })
check("from another attempt (nonce): refused", threw { _ = try ChatGPTIDToken.validate(token, jwks: ecKeys, clientID: "oaiapp_new", nonce: "other", now: now) })
check("out of date: refused", threw { _ = try ChatGPTIDToken.validate(token, jwks: ecKeys, clientID: "oaiapp_new", nonce: first.nonce, now: now.addingTimeInterval(4000)) })
var forged = claims; forged["sub"] = "someone-else"
let parts = token.split(separator: ".").map(String.init)
let swapped = parts[0] + "." + ChatGPTSignIn.base64url(try! JSONSerialization.data(withJSONObject: forged)) + "." + parts[2]
check("contents changed after signing: refused", threw { _ = try ChatGPTIDToken.validate(swapped, jwks: ecKeys, clientID: "oaiapp_new", nonce: first.nonce, now: now) })
var elsewhere = claims; elsewhere["iss"] = "https://example.com"
token = jwt(["alg": "ES256", "kid": "k1"], elsewhere, sign: ecSign)
check("issued by someone else: refused", threw { _ = try ChatGPTIDToken.validate(token, jwks: ecKeys, clientID: "oaiapp_new", nonce: first.nonce, now: now) })
token = jwt(["alg": "none"], claims, sign: { _ in Data() })
check("unsigned ('alg: none'): refused", threw { _ = try ChatGPTIDToken.validate(token, jwks: ecKeys, clientID: "oaiapp_new", nonce: first.nonce, now: now) })

// The same with an RSA key, which also checks the key's numbers are packed the way the system reads them.
let rsaKey = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
let exported = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(rsaKey)!, nil)! as Data
func integers(_ der: Data) -> [Data] {      // SEQUENCE { INTEGER modulus, INTEGER exponent }
    var bytes = Array(der), found: [Data] = []
    func size(_ at: inout Int) -> Int {
        let firstByte = Int(bytes[at]); at += 1
        if firstByte < 128 { return firstByte }
        var total = 0
        for _ in 0..<(firstByte & 0x7f) { total = total << 8 | Int(bytes[at]); at += 1 }
        return total
    }
    var at = 1
    _ = size(&at)
    while at < bytes.count, bytes[at] == 0x02 {
        at += 1
        let count = size(&at)
        found.append(Data(bytes[at..<at + count])); at += count
    }
    bytes = []
    return found
}
let numbers = integers(exported)
check("the RSA key is packed exactly as the system exports it", ChatGPTIDToken.rsaPublicKey(modulus: numbers[0], exponent: numbers[1]) == exported)
let rsaKeys = try! JSONSerialization.data(withJSONObject: ["keys": [["kty": "RSA", "kid": "r1",
    "n": ChatGPTSignIn.base64url(numbers[0].drop { $0 == 0 }), "e": ChatGPTSignIn.base64url(numbers[1])]]])
token = jwt(["alg": "RS256", "kid": "r1"], claims, sign: { SecKeyCreateSignature(rsaKey, .rsaSignatureMessagePKCS1v15SHA256, $0 as CFData, nil)! as Data })
check("a properly signed ID token gives the account (RS256)", (try? ChatGPTIDToken.validate(token, jwks: rsaKeys, clientID: "oaiapp_new", nonce: first.nonce, now: now))?.subject == "user-1")
check("signed with a key the issuer does not publish: refused", threw { _ = try ChatGPTIDToken.validate(token, jwks: ecKeys, clientID: "oaiapp_new", nonce: first.nonce, now: now) })

// 15. The plan's models, and its ways of saying no
let listed = ChatGPTAccount.readModels(Data(#"{"models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},{"slug":"internal-x","display_name":"Hidden","visibility":"hide"},{"slug":"gpt-6.2-astra","display_name":"GPT-6.2 Astra","visibility":"list"}]}"#.utf8))
check("only the models marked for listing are offered, in OpenAI's order", listed.map(\.id) == ["gpt-6.2-sol", "gpt-6.2-astra"] && listed.first?.name == "GPT-6.2 Sol")
check("a plan limit gets a sentence that says where to look", OpenAIEngine.failure(code: "subscription_sharing_usage_limit_exceeded", message: "raw", status: 429).localizedDescription
        == "Your ChatGPT plan has reached a usage limit. See Manage usage in Glossbeam settings.")
check("an account that cannot share its plan is told so", OpenAIEngine.failure(code: "subscription_sharing_user_not_eligible", message: "raw", status: 403).localizedDescription
        == "This ChatGPT account cannot use its plan in other apps.")
check("codes that end a saved sign-in are all known", ["invalid_grant", "refresh_token_reused", "refresh_token_expired"].allSatisfy(ChatGPTSignIn.signInAgainCodes.contains))

print("\n\(failures == 0 ? "all checks passed" : "\(failures) failed")")
exit(failures == 0 ? 0 : 1)
