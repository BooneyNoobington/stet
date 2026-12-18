import CryptoKit
import Foundation
import Security

/// A service that confirms, with its signature, that a checksum existed at a point in time
/// (RFC 3161). Zadur only ever sends the SHA-256 of what it stamps, never text.
public struct TimestampAuthority: Codable, Hashable, Identifiable {
    public var name: String
    public var url: String
    public var id: String { url }

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }

    /// Free services of two large certificate authorities; no account needed. Their certificates
    /// are in every common trust store, so anyone can check the stamps with standard tools.
    public static let defaults = [
        TimestampAuthority(name: "DigiCert", url: "http://timestamp.digicert.com"),
        TimestampAuthority(name: "Sectigo", url: "http://timestamp.sectigo.com"),
    ]
}

public enum TimestampError: Error, LocalizedError, Equatable {
    case unreachable(String, String)
    case refused(String, String)
    case invalid(String, String)
    case mismatch(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let name, let detail): "\(name) ist nicht erreichbar: \(detail)"
        case .refused(let name, let detail): "\(name) hat keinen Zeitstempel ausgestellt: \(detail)"
        case .invalid(let name, let detail): "Die Antwort von \(name) ist kein gültiger Zeitstempel: \(detail)"
        case .mismatch(let name): "Der Zeitstempel von \(name) gilt nicht für diese Prüfsumme."
        }
    }
}

/// A stamp as the authority returned it.
public struct TrustedTimestamp: Equatable {
    public let authority: String
    /// The complete response, DER encoded: what `openssl ts -verify -in` reads.
    public let response: Data
    public let time: Date
    public let digest: Data
}

/// What a stamp vouches for, after checking the authority's signature.
public struct TimestampVerification: Equatable {
    public let time: Date
    public let digest: Data
    public let serial: String
    public let policy: String
    public let nonce: [UInt8]?
    /// The name in the authority's certificate.
    public let signer: String
    /// True if the authority's certificate chains to a trusted root (as of the stamped time).
    public let trusted: Bool
    public let trustProblem: String?
    /// The chain the system built for the authority's certificate, DER, its own first, root last.
    public let chain: [Data]
    /// The certificates inside the stamp (what `openssl ts -verify -untrusted` needs).
    public let embedded: [Data]
}

public enum RFC3161 {
    static let sha256OID = "2.16.840.1.101.3.4.2.1"
    static let tstInfoOID = "1.2.840.113549.1.9.16.1.4"

    /// A TimeStampReq for a SHA-256 digest, asking for the authority's certificate in the reply.
    public static func request(digest: Data, nonce: [UInt8]) -> Data {
        let imprint = DER.sequence([DER.sequence([DER.oid(sha256OID), DER.null]), DER.octetString(Array(digest))])
        return Data(DER.sequence([DER.integer(1), imprint, DER.integer(nonce), DER.boolean(true)]))
    }

    /// Status (0 = granted, 1 = granted with modifications), the service's explanation and the token.
    static func parseResponse(_ data: Data) throws -> (status: Int, text: String?, token: [UInt8]?) {
        let parts = try DER.parse(Array(data)).children()
        guard let statusInfo = parts.first, statusInfo.tag == 0x30 else { throw DER.Failure.unsupported }
        let statusParts = try statusInfo.children()
        guard let status = statusParts.first, status.tag == 0x02 else { throw DER.Failure.unsupported }
        var text: String?
        if statusParts.count > 1, statusParts[1].tag == 0x30 {
            text = try statusParts[1].children().map { String(decoding: $0.content, as: UTF8.self) }.joined(separator: " ")
        }
        return (DER.integerValue(status.content), text, parts.count > 1 ? parts[1].encoded : nil)
    }

    struct TSTInfo {
        let policy: String
        let hashAlgorithm: String
        let digest: Data
        let serial: String
        let time: Date
        let nonce: [UInt8]?
    }

    static func parseTSTInfo(_ bytes: [UInt8]) throws -> TSTInfo {
        let fields = try DER.parse(bytes).children()
        guard fields.count >= 5, fields[1].tag == 0x06, fields[2].tag == 0x30, fields[3].tag == 0x02, fields[4].tag == 0x18,
              let time = DER.generalizedTime(fields[4].content)
        else { throw DER.Failure.unsupported }
        let imprint = try fields[2].children()
        guard imprint.count == 2, let algorithm = try imprint[0].children().first, imprint[1].tag == 0x04 else {
            throw DER.Failure.unsupported
        }
        let nonce = fields.dropFirst(5).first { $0.tag == 0x02 }.map { Array($0.content.drop { $0 == 0 }) }
        return TSTInfo(
            policy: DER.oidString(fields[1].content),
            hashAlgorithm: DER.oidString(algorithm.content),
            digest: Data(imprint[1].content),
            serial: fields[3].content.map { String(format: "%02x", $0) }.joined(),
            time: time,
            nonce: nonce
        )
    }

    /// Checks a response: the authority's signature over the stamp, its certificate (as of the
    /// stamped time; `anchors` replaces the system's roots, for tests) and what it stamped.
    public static func verify(_ response: Data, anchors: [SecCertificate]? = nil) throws -> TimestampVerification {
        let parsed = try parseResponse(response)
        guard parsed.status <= 1, let token = parsed.token else {
            throw TimestampError.refused("Der Dienst", parsed.text ?? "Status \(parsed.status)")
        }
        return try verifyToken(token, anchors: anchors)
    }

    /// The same for the token alone. The check is ZadurKit's own (`CMSSignature`): Apple's
    /// `CMSDecoder` exists only on the Mac (ZadurCore's tests compare the two).
    static func verifyToken(_ token: [UInt8], anchors: [SecCertificate]?) throws -> TimestampVerification {
        func invalid(_ detail: String) -> TimestampError { .invalid("Der Dienst", detail) }
        let signature: CMSSignature
        do { signature = try CMSSignature(token) } catch { throw invalid("kein CMS-Umschlag") }
        guard signature.contentType == tstInfoOID, let content = signature.content else { throw invalid("kein Zeitstempel-Inhalt") }
        guard signature.signers.count == 1 else { throw invalid("\(signature.signers.count) Unterschriften") }
        let signer: SecCertificate
        do {
            signer = try signature.check(signature.signers[0], over: content, allowsSHA1: true)
        } catch CMSSignature.Problem.mismatch {
            throw invalid("die Unterschrift passt nicht")
        } catch {
            throw invalid("Unterschrift nicht prüfbar")
        }
        let info = try parseTSTInfo(content)
        guard info.hashAlgorithm == sha256OID else { throw invalid("kein SHA-256") }

        let policy = SecPolicyCreateWithProperties(kSecPolicyAppleTimeStamping, nil) ?? SecPolicyCreateBasicX509()
        let trust = signature.trust(in: signer, policy: policy, at: info.time, anchors: anchors)
        return TimestampVerification(
            time: info.time, digest: info.digest, serial: info.serial, policy: info.policy, nonce: info.nonce,
            signer: SecCertificateCopySubjectSummary(signer) as String? ?? "?",
            trusted: trust.trusted, trustProblem: trust.problem, chain: trust.chain,
            embedded: signature.certificates.map { SecCertificateCopyData($0) as Data }
        )
    }

    /// Certificates as PEM, e.g. for `openssl … -CAfile`.
    public static func pem(_ certificates: [Data]) -> String {
        certificates.map { der in
            let lines = der.base64EncodedString().chunked(64)
            return "-----BEGIN CERTIFICATE-----\n" + lines.joined(separator: "\n") + "\n-----END CERTIFICATE-----\n"
        }.joined()
    }
}

/// Fetches stamps. The transport is replaceable so tests can use a local authority.
public struct TimestampClient {
    public typealias Transport = (URL, Data) async throws -> Data
    public var transport: Transport
    /// Replaces the system's trusted roots when checking replies (tests only).
    public var anchors: [SecCertificate]?

    public init(transport: @escaping Transport = TimestampClient.http, anchors: [SecCertificate]? = nil) {
        self.transport = transport
        self.anchors = anchors
    }

    public static func http(_ url: URL, _ body: Data) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/timestamp-reply", forHTTPHeaderField: "Accept")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return data
    }

    /// Asks `authority` to stamp a SHA-256 digest and checks the reply before returning it.
    public func stamp(_ digest: Data, at authority: TimestampAuthority) async throws -> TrustedTimestamp {
        guard let url = URL(string: authority.url), url.scheme == "http" || url.scheme == "https" else {
            throw TimestampError.unreachable(authority.name, "Die Adresse „\(authority.url)“ ist ungültig.")
        }
        var nonce = (0..<8).map { _ in UInt8.random(in: 0...255) }
        nonce[0] = (nonce[0] & 0x7f) | 0x01
        let response: Data
        do {
            response = try await transport(url, RFC3161.request(digest: digest, nonce: nonce))
        } catch {
            throw TimestampError.unreachable(authority.name, error.localizedDescription)
        }
        let parsed: (status: Int, text: String?, token: [UInt8]?)
        do {
            parsed = try RFC3161.parseResponse(response)
        } catch {
            throw TimestampError.invalid(authority.name, "unlesbare Antwort")
        }
        guard parsed.status <= 1, let token = parsed.token else {
            throw TimestampError.refused(authority.name, parsed.text ?? "Status \(parsed.status)")
        }
        let verification: TimestampVerification
        do {
            verification = try RFC3161.verifyToken(token, anchors: anchors)
        } catch TimestampError.invalid(_, let detail) {
            throw TimestampError.invalid(authority.name, detail)
        }
        guard verification.digest == digest, verification.nonce == Array(nonce.drop { $0 == 0 }) else {
            throw TimestampError.mismatch(authority.name)
        }
        return TrustedTimestamp(authority: authority.name, response: response, time: verification.time, digest: digest)
    }
}

extension Data {
    package var sha256: Data { Data(SHA256.hash(data: self)) }
    /// Only for naming certificates as other tools do; nothing relies on it being safe.
    var sha1Hex: String { Insecure.SHA1.hash(data: self).map { String(format: "%02x", $0) }.joined() }
    package var hex: String { map { String(format: "%02x", $0) }.joined() }

    package init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}

extension String {
    func chunked(_ size: Int) -> [String] {
        var result: [String] = []
        var index = startIndex
        while index < endIndex {
            let next = self.index(index, offsetBy: size, limitedBy: endIndex) ?? endIndex
            result.append(String(self[index..<next]))
            index = next
        }
        return result
    }
}
