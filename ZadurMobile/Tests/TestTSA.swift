import CryptoKit
import Foundation
import Security
@testable import ZadurKit

/// A timestamp service inside the tests, with a throwaway authority: what `LocalTestTSA` is on the
/// Mac, where openssl answers. Nothing leaves the device.
final class TestTSA {
    let caCertificate: SecCertificate
    private(set) var requests = 0
    private let key = P256.Signing.PrivateKey()
    private let certificate: [UInt8]

    init() throws {
        let caKey = P256.Signing.PrivateKey()
        let ca = try Self.certificate(serial: 1, subject: "Zadur Test CA", key: caKey.publicKey, issuer: "Zadur Test CA", issuerKey: caKey, extensions: [
            Self.critical("2.5.29.19", DER.sequence([DER.boolean(true)])),
            Self.critical("2.5.29.15", [0x03, 0x02, 0x01, 0x06]),  // signs certificates and lists
        ])
        certificate = try Self.certificate(serial: 2, subject: "Zadur Test TSA", key: key.publicKey, issuer: "Zadur Test CA", issuerKey: caKey, extensions: [
            Self.critical("2.5.29.15", [0x03, 0x02, 0x07, 0x80]),  // signs
            Self.critical("2.5.29.37", DER.sequence([DER.oid("1.3.6.1.5.5.7.3.8")])),  // timestamps
        ])
        guard let made = SecCertificateCreateWithData(nil, Data(ca) as CFData) else { throw CocoaError(.coderInvalidValue) }
        caCertificate = made
    }

    var client: TimestampClient {
        TimestampClient(transport: { [self] _, query in try respond(query) }, anchors: [caCertificate])
    }

    func respond(_ query: Data) throws -> Data {
        requests += 1
        let fields = try DER.parse(Array(query)).children()
        let nonce = fields.first { $0.tag == 0x02 && $0.encoded != fields[0].encoded }
        let info = DER.sequence([
            DER.integer(1), DER.oid("1.2.3.4.1"), fields[1].encoded, DER.integer(requests), Self.time(Date()), nonce?.encoded ?? [],
        ])
        let type = DER.oid(RFC3161.tstInfoOID), sha256 = DER.sequence([DER.oid(RFC3161.sha256OID), DER.null])
        func attribute(_ oid: String, _ value: [UInt8]) -> [UInt8] { DER.sequence([DER.oid(oid), DER.encode(0x31, value)]) }
        let attributes = attribute("1.2.840.113549.1.9.3", type)
            + attribute("1.2.840.113549.1.9.4", DER.octetString(Array(SHA256.hash(data: info))))
            // Which certificate signed, by SHA-1 for older readers (macOS's LibreSSL) and by SHA-256.
            + attribute("1.2.840.113549.1.9.16.2.12", DER.sequence([DER.sequence([DER.sequence([DER.octetString(Array(Insecure.SHA1.hash(data: certificate)))])])]))
            + attribute("1.2.840.113549.1.9.16.2.47", DER.sequence([DER.sequence([DER.sequence([DER.octetString(Array(SHA256.hash(data: certificate)))])])]))
        let signature = try key.signature(for: DER.encode(0x31, attributes))
        let signer = DER.sequence([
            DER.integer(1), DER.sequence([Self.name("Zadur Test CA"), DER.integer(2)]), sha256, DER.encode(0xa0, attributes),
            DER.sequence([DER.oid("1.2.840.10045.4.3.2")]), DER.octetString(Array(signature.derRepresentation)),
        ])
        let signed = DER.sequence([
            DER.integer(3), DER.encode(0x31, sha256), DER.sequence([type, DER.encode(0xa0, DER.octetString(info))]),
            DER.encode(0xa0, certificate), DER.encode(0x31, signer),
        ])
        let token = DER.sequence([DER.oid("1.2.840.113549.1.7.2"), DER.encode(0xa0, signed)])
        return Data(DER.sequence([DER.sequence([DER.integer(0)]), token]))
    }

    private static func critical(_ oid: String, _ value: [UInt8]) -> [UInt8] {
        DER.sequence([DER.oid(oid), DER.boolean(true), DER.octetString(value)])
    }

    private static func name(_ text: String) -> [UInt8] {
        DER.sequence([DER.encode(0x31, DER.sequence([DER.oid("2.5.4.3"), DER.encode(0x0c, Array(text.utf8))]))])
    }

    /// `short`: with a year of two digits, as certificates must have it until 2049 (RFC 5280).
    private static func time(_ date: Date, short: Bool = false) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = short ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
        return DER.encode(short ? 0x17 : 0x18, Array(formatter.string(from: date).utf8))
    }

    private static func certificate(serial: Int, subject: String, key: P256.Signing.PublicKey, issuer: String, issuerKey: P256.Signing.PrivateKey,
                                    extensions: [[UInt8]]) throws -> [UInt8] {
        let algorithm = DER.sequence([DER.oid("1.2.840.10045.4.3.2")])
        let validity = DER.sequence([time(Date(timeIntervalSinceNow: -86_400), short: true), time(Date(timeIntervalSinceNow: 30 * 86_400), short: true)])
        let body = DER.sequence([
            DER.encode(0xa0, DER.integer(2)), DER.integer(serial), algorithm, name(issuer), validity, name(subject),
            Array(key.derRepresentation), DER.encode(0xa3, DER.sequence(extensions)),
        ])
        let signature = try issuerKey.signature(for: body)
        return DER.sequence([body, algorithm, DER.encode(0x03, [0] + Array(signature.derRepresentation))])
    }
}
