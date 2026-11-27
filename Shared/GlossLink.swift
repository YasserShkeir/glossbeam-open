import CryptoKit
import Foundation
import Network

/// The link between the Mac and the phone: Bonjour discovery on the local
/// network (or peer-to-peer Wi-Fi), TCP, and TLS keyed by the pairing code.
/// A device without the code can neither read the stream nor connect.
enum GlossLink {
    static let serviceType = "_glossbeam._tcp"
    static let defaultPort: UInt16 = 47611
    static let protocolVersion = 1

    // No I, L, O, U, 0 or 1: nothing that reads two ways when typed by hand.
    private static let alphabet = Array("ABCDEFGHJKMNPQRSTVWXYZ23456789")
    static let codeLength = 20

    /// 20 characters from a 30-letter alphabet: about 98 bits.
    static func newPairingCode() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<codeLength).map { _ in alphabet.randomElement(using: &generator)! })
    }

    static func normalize(_ code: String) -> String {
        String(code.uppercased().filter { alphabet.contains($0) })
    }

    static func isValid(_ code: String) -> Bool {
        normalize(code).count == codeLength
    }

    /// ABCDE-FGHJK-MNPQR-STVWX
    static func display(_ code: String) -> String {
        let clean = Array(normalize(code))
        return stride(from: 0, to: clean.count, by: 5)
            .map { String(clean[$0..<min($0 + 5, clean.count)]) }
            .joined(separator: "-")
    }

    static func parameters(pairingCode: String) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 4
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3

        let tls = NWProtocolTLS.Options()
        let key = SymmetricKey(data: Data(normalize(pairingCode).utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data("glossbeam-link-v1".utf8), using: key)
        let psk = mac.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("glossbeam".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(options, psk as __DispatchData, identity as __DispatchData)
        // TLS_PSK_WITH_AES_128_GCM_SHA256
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00A8)!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }
}

/// What the Mac shows as a QR code and the phone scans.
struct PairingInvite: Equatable {
    var code: String
    var macName: String?
    var host: String?
    var port: UInt16?

    var url: URL {
        var components = URLComponents()
        components.scheme = "glossbeam"
        components.host = "pair"
        var items = [URLQueryItem(name: "c", value: GlossLink.normalize(code))]
        if let macName { items.append(URLQueryItem(name: "n", value: macName)) }
        if let host { items.append(URLQueryItem(name: "h", value: host)) }
        if let port { items.append(URLQueryItem(name: "p", value: String(port))) }
        components.queryItems = items
        return components.url!
    }

    init(code: String, macName: String? = nil, host: String? = nil, port: UInt16? = nil) {
        self.code = code
        self.macName = macName
        self.host = host
        self.port = port
    }

    /// Accepts a glossbeam://pair URL or a bare code.
    init?(scanned text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: trimmed), components.scheme == "glossbeam", components.host == "pair" {
            let items = components.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard let code = value("c"), GlossLink.isValid(code) else { return nil }
            self.init(code: GlossLink.normalize(code),
                      macName: value("n"),
                      host: value("h"),
                      port: value("p").flatMap { UInt16($0) })
        } else if GlossLink.isValid(trimmed) {
            self.init(code: GlossLink.normalize(trimmed))
        } else {
            return nil
        }
    }
}
