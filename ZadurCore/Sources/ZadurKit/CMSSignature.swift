import CryptoKit
import Foundation
import Security

/// A CMS signature (RFC 5652, once PKCS #7): what timestamp services put around a stamp, and
/// S/MIME certificates on a version. Read and checked with `DER` and Apple's Security framework,
/// whose own CMS reader (`CMSDecoder`) isn't on iPad and iPhone.
struct CMSSignature {
    /// What is wrong with a signature.
    enum Problem: Error {
        case malformed
        /// The signer's certificate isn't in the signature.
        case noCertificate
        /// An algorithm this reader doesn't know (or SHA-1, where it isn't safe).
        case unsupported
        /// The signature doesn't fit what it's said to be for.
        case mismatch
    }

    struct Signer {
        fileprivate let id: DER.Node
        fileprivate let digestAlgorithm: String
        /// As they were signed: a SET, whatever tag they carry in the signature.
        fileprivate let signedAttributes: [UInt8]?
        fileprivate let attributes: [String: DER.Node]
        fileprivate let signatureAlgorithm: String
        fileprivate let signature: Data
    }

    /// The type of what's signed, e.g. a timestamp's.
    let contentType: String
    /// What's signed, if it's inside (a signature on a version is apart from it).
    let content: [UInt8]?
    let certificates: [SecCertificate]
    let signers: [Signer]

    private enum OID {
        static let signedData = "1.2.840.113549.1.7.2"
        static let contentType = "1.2.840.113549.1.9.3"
        static let messageDigest = "1.2.840.113549.1.9.4"
        static let signingCertificate = "1.2.840.113549.1.9.16.2.12"
        static let signingCertificateV2 = "1.2.840.113549.1.9.16.2.47"
        static let subjectKeyIdentifier = "2.5.29.14"
    }

    init(_ bytes: [UInt8]) throws {
        let outer = try DER.parse(bytes).children()
        guard outer.count >= 2, outer[0].tag == 0x06, DER.oidString(outer[0].content) == OID.signedData, outer[1].tag == 0xa0,
              let signedData = try outer[1].children().first, signedData.tag == 0x30
        else { throw Problem.malformed }
        let fields = try signedData.children()
        guard fields.count >= 4, fields[2].tag == 0x30, let infos = fields.last, infos.tag == 0x31 else { throw Problem.malformed }

        let encapsulated = try fields[2].children()
        guard let type = encapsulated.first, type.tag == 0x06 else { throw Problem.malformed }
        contentType = DER.oidString(type.content)
        if encapsulated.count > 1, encapsulated[1].tag == 0xa0, let octets = try encapsulated[1].children().first {
            content = try Self.octets(octets)
        } else {
            content = nil
        }
        certificates = try fields.dropFirst(3).first { $0.tag == 0xa0 }?.children()
            .compactMap { SecCertificateCreateWithData(nil, Data($0.encoded) as CFData) } ?? []
        signers = try infos.children().map(Self.signer)
    }

    /// An octet string's bytes; in BER it may come in pieces.
    private static func octets(_ node: DER.Node) throws -> [UInt8] {
        switch node.tag {
        case 0x04: node.content
        case 0x24: try node.children().flatMap(octets)
        default: throw Problem.malformed
        }
    }

    private static func signer(_ node: DER.Node) throws -> Signer {
        let fields = try node.children()
        guard fields.count >= 5, fields[2].tag == 0x30, let digest = try fields[2].children().first else { throw Problem.malformed }
        var rest = fields.dropFirst(3)
        var signed: [UInt8]?
        var attributes: [String: DER.Node] = [:]
        if let set = rest.first, set.tag == 0xa0 {
            rest = rest.dropFirst()
            signed = DER.encode(0x31, set.content)
            for attribute in try set.children() {
                let parts = try attribute.children()
                guard parts.count == 2, parts[0].tag == 0x06, let value = try parts[1].children().first else { throw Problem.malformed }
                // Each kind of attribute is there once (RFC 5652, 5.3).
                guard attributes.updateValue(value, forKey: DER.oidString(parts[0].content)) == nil else { throw Problem.malformed }
            }
        }
        guard rest.count >= 2, let algorithm = rest.first, let signature = rest.dropFirst().first,
              algorithm.tag == 0x30, signature.tag == 0x04, let name = try algorithm.children().first
        else { throw Problem.malformed }
        return Signer(id: fields[1], digestAlgorithm: DER.oidString(digest.content), signedAttributes: signed, attributes: attributes,
                      signatureAlgorithm: DER.oidString(name.content), signature: Data(signature.content))
    }

    // MARK: Checking

    /// Checks that `signer` signed `content` and returns its certificate. Whether that
    /// certificate can be trusted is another question (`trust`).
    ///
    /// `allowsSHA1`: for timestamps, as Apple's reader and openssl take them (some services,
    /// and macOS's own openssl, still sign with it). Nobody can prepare a collision there: the
    /// service puts its time and a serial number into what it signs.
    func check(_ signer: Signer, over content: [UInt8], allowsSHA1: Bool = false) throws -> SecCertificate {
        guard let certificate = certificates.first(where: { Self.matches(signer.id, $0) }) else { throw Problem.noCertificate }
        guard let hash = Hash(digestOID: signer.digestAlgorithm), hash != .sha1 || allowsSHA1 else { throw Problem.unsupported }
        let signedBytes: [UInt8]
        if let attributes = signer.signedAttributes {
            // The signature is over the attributes; they name the content by its checksum.
            guard let digest = signer.attributes[OID.messageDigest], let type = signer.attributes[OID.contentType] else { throw Problem.malformed }
            guard digest.content == hash.digest(content), DER.oidString(type.content) == contentType else { throw Problem.mismatch }
            signedBytes = attributes
        } else {
            signedBytes = content
        }
        guard let key = SecCertificateCopyKey(certificate) else { throw Problem.unsupported }
        guard let (algorithm, used) = Self.algorithm(signer.signatureAlgorithm, hash), used != .sha1 || allowsSHA1 else { throw Problem.unsupported }
        guard SecKeyVerifySignature(key, algorithm, Data(signedBytes) as CFData, signer.signature as CFData, nil),
              try Self.names(signer, certificate)
        else { throw Problem.mismatch }
        return certificate
    }

    private enum Hash {
        case sha1, sha256, sha384, sha512

        init?(digestOID: String) {
            switch digestOID {
            case "1.3.14.3.2.26": self = .sha1
            case "2.16.840.1.101.3.4.2.1": self = .sha256
            case "2.16.840.1.101.3.4.2.2": self = .sha384
            case "2.16.840.1.101.3.4.2.3": self = .sha512
            default: return nil
            }
        }

        func digest(_ bytes: [UInt8]) -> [UInt8] {
            switch self {
            case .sha1: Array(Insecure.SHA1.hash(data: bytes))
            case .sha256: Array(SHA256.hash(data: bytes))
            case .sha384: Array(SHA384.hash(data: bytes))
            case .sha512: Array(SHA512.hash(data: bytes))
            }
        }

        var rsa: SecKeyAlgorithm {
            switch self {
            case .sha1: .rsaSignatureMessagePKCS1v15SHA1
            case .sha256: .rsaSignatureMessagePKCS1v15SHA256
            case .sha384: .rsaSignatureMessagePKCS1v15SHA384
            case .sha512: .rsaSignatureMessagePKCS1v15SHA512
            }
        }

        var rsaPSS: SecKeyAlgorithm {
            switch self {
            case .sha1: .rsaSignatureMessagePSSSHA1
            case .sha256: .rsaSignatureMessagePSSSHA256
            case .sha384: .rsaSignatureMessagePSSSHA384
            case .sha512: .rsaSignatureMessagePSSSHA512
            }
        }

        var ecdsa: SecKeyAlgorithm {
            switch self {
            case .sha1: .ecdsaSignatureMessageX962SHA1
            case .sha256: .ecdsaSignatureMessageX962SHA256
            case .sha384: .ecdsaSignatureMessageX962SHA384
            case .sha512: .ecdsaSignatureMessageX962SHA512
            }
        }
    }

    /// Some algorithms name their checksum themselves, others leave it to `hash`.
    private static func algorithm(_ oid: String, _ hash: Hash) -> (SecKeyAlgorithm, Hash)? {
        func rsa(_ hash: Hash) -> (SecKeyAlgorithm, Hash) { (hash.rsa, hash) }
        func ecdsa(_ hash: Hash) -> (SecKeyAlgorithm, Hash) { (hash.ecdsa, hash) }
        return switch oid {
        case "1.2.840.113549.1.1.1": rsa(hash)
        case "1.2.840.113549.1.1.5": rsa(.sha1)
        case "1.2.840.113549.1.1.11": rsa(.sha256)
        case "1.2.840.113549.1.1.12": rsa(.sha384)
        case "1.2.840.113549.1.1.13": rsa(.sha512)
        case "1.2.840.113549.1.1.10": (hash.rsaPSS, hash)
        case "1.2.840.10045.2.1": ecdsa(hash)
        case "1.2.840.10045.4.1": ecdsa(.sha1)
        case "1.2.840.10045.4.3.2": ecdsa(.sha256)
        case "1.2.840.10045.4.3.3": ecdsa(.sha384)
        case "1.2.840.10045.4.3.4": ecdsa(.sha512)
        default: nil
        }
    }

    /// A timestamp says in its signed part which certificate it was made with (RFC 5035), so
    /// nobody can put another with the same key in its place. True if it says nothing.
    private static func names(_ signer: Signer, _ certificate: SecCertificate) throws -> Bool {
        let der = Array(SecCertificateCopyData(certificate) as Data)
        func first(_ oid: String) throws -> [DER.Node]? {
            guard let attribute = signer.attributes[oid] else { return nil }
            guard let id = try attribute.children().first?.children().first else { throw Problem.malformed }
            return try id.children()
        }
        if let id = try first(OID.signingCertificateV2) {
            var hash = Hash.sha256
            if let algorithm = id.first, algorithm.tag == 0x30, let name = try algorithm.children().first {
                guard let named = Hash(digestOID: DER.oidString(name.content)) else { throw Problem.unsupported }
                hash = named
            }
            return id.first { $0.tag == 0x04 }?.content == hash.digest(der)
        }
        if let id = try first(OID.signingCertificate) {
            return id.first { $0.tag == 0x04 }?.content == Hash.sha1.digest(der)
        }
        return true
    }

    /// Whether a signer's ID (issuer and serial number, or the key's identifier) means `certificate`.
    private static func matches(_ id: DER.Node, _ certificate: SecCertificate) -> Bool {
        guard let fields = try? DER.parse(Array(SecCertificateCopyData(certificate) as Data)).children().first?.children() else { return false }
        // version [0] (optional), serial number, algorithm, issuer, validity, subject, key, …
        let body = Array(fields.first?.tag == 0xa0 ? fields.dropFirst() : fields[...])
        guard body.count >= 6 else { return false }
        if id.tag == 0x30 {
            guard let parts = try? id.children(), parts.count == 2 else { return false }
            return parts[0].encoded == body[2].encoded && parts[1].content == body[0].content
        }
        guard id.tag == 0x80, let extensions = try? body.first(where: { $0.tag == 0xa3 })?.children().first?.children() else { return false }
        for item in extensions {
            guard let parts = try? item.children(), let name = parts.first, DER.oidString(name.content) == OID.subjectKeyIdentifier,
                  let value = parts.last, value.tag == 0x04, let key = try? DER.parse(value.content)
            else { continue }
            return key.content == id.content
        }
        return false
    }

    /// Whether `certificate` leads to a root this device trusts (as of `date`; nil: now). `anchors`
    /// replaces the system's roots, for tests. With the chain found, its own certificate first.
    func trust(in certificate: SecCertificate, policy: SecPolicy, at date: Date?, anchors: [SecCertificate]? = nil)
        -> (trusted: Bool, problem: String?, chain: [Data])
    {
        let own = SecCertificateCopyData(certificate) as Data
        var created: SecTrust?
        let others = certificates.filter { SecCertificateCopyData($0) as Data != own }
        guard SecTrustCreateWithCertificates([certificate] + others as CFArray, policy, &created) == errSecSuccess, let trust = created else {
            return (false, "Das Zertifikat lässt sich nicht prüfen.", [own])
        }
        if let date { SecTrustSetVerifyDate(trust, date as CFDate) }
        SecTrustSetNetworkFetchAllowed(trust, false)
        if let anchors { SecTrustSetAnchorCertificates(trust, anchors as CFArray) }
        var error: CFError?
        let trusted = SecTrustEvaluateWithError(trust, &error)
        let chain = ((SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []).map { SecCertificateCopyData($0) as Data }
        return (trusted, trusted ? nil : error.map { CFErrorCopyDescription($0) as String }, chain.isEmpty ? [own] : chain)
    }
}
