import CryptoKit
import Foundation
import Security

/// An SSH public key as `ssh-keygen` writes it: `ssh-ed25519 AAAA… comment`.
public struct SSHPublicKey: Equatable, Sendable {
    /// `ssh-ed25519`, `ecdsa-sha2-nistp256`, …
    public let type: String
    /// The key as SSH encodes it (what's in the line as Base64).
    public let blob: Data
    public let comment: String

    /// nil if the line isn't a key.
    public init?(line: some StringProtocol) {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2, let blob = Data(base64Encoded: parts[1]) else { return nil }
        self.init(blob: blob, comment: parts.count > 2 ? parts[2] : "")
        guard type == parts[0] else { return nil }
    }

    /// nil if the bytes aren't a key.
    init?(blob: Data, comment: String = "") {
        var reader = SSHReader(blob)
        guard let type = reader.text() else { return nil }
        self.type = type
        self.blob = blob
        self.comment = comment
    }

    public init(_ key: Curve25519.Signing.PublicKey, comment: String = "") {
        type = "ssh-ed25519"
        blob = SSHReader.string(type) + SSHReader.string(key.rawRepresentation)
        self.comment = comment
    }

    /// Type and key, without the comment.
    public var key: String { type + " " + blob.base64EncodedString() }
    /// With the comment, as in a `.pub` file.
    public var line: String { comment.isEmpty ? key : key + " " + comment }
    /// As `ssh-keygen -l` and git show it: `SHA256:` and Base64 without padding.
    public var fingerprint: String {
        "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// Whether `signature` (in SSH's encoding) is this key's for `data`; nil if the key is of a
    /// kind Zadur can't check itself (e.g. a hardware token's, `sk-…`).
    func verify(_ signature: Data, for data: Data) -> Bool? {
        var key = SSHReader(blob), parts = SSHReader(signature)
        _ = key.text()
        guard let algorithm = parts.text(), let value = parts.data() else { return false }
        switch type {
        case "ssh-ed25519":
            guard algorithm == type, let raw = key.data(), let own = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
            return own.isValidSignature(value, for: data)
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            var numbers = SSHReader(value)
            guard algorithm == type, key.text() != nil, let point = key.data(), let r = numbers.data(), let s = numbers.data() else { return false }
            /// Both numbers side by side, each as long as the curve wants it.
            func raw(_ size: Int) -> Data? {
                let r = r.drop { $0 == 0 }, s = s.drop { $0 == 0 }
                guard r.count <= size, s.count <= size else { return nil }
                return Data(count: size - r.count) + r + Data(count: size - s.count) + s
            }
            if type.hasSuffix("256") {
                guard let own = try? P256.Signing.PublicKey(x963Representation: point), let raw = raw(32),
                      let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
                return own.isValidSignature(signature, for: data)
            }
            if type.hasSuffix("384") {
                guard let own = try? P384.Signing.PublicKey(x963Representation: point), let raw = raw(48),
                      let signature = try? P384.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
                return own.isValidSignature(signature, for: data)
            }
            guard let own = try? P521.Signing.PublicKey(x963Representation: point), let raw = raw(66),
                  let signature = try? P521.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
            return own.isValidSignature(signature, for: data)
        case "ssh-rsa":
            guard let exponent = key.data(), let modulus = key.data() else { return false }
            let der = Data(DER.sequence([DER.integer(Array(modulus)), DER.integer(Array(exponent))]))
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as [CFString: Any]
            guard let own = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) else { return false }
            let scheme: SecKeyAlgorithm
            switch algorithm {
            case "rsa-sha2-512": scheme = .rsaSignatureMessagePKCS1v15SHA512
            case "rsa-sha2-256": scheme = .rsaSignatureMessagePKCS1v15SHA256
            default: return false  // SHA-1
            }
            return SecKeyVerifySignature(own, scheme, data as CFData, value as CFData, nil)
        default:
            return nil
        }
    }
}

/// OpenSSH's signatures on files and git versions (`ssh-keygen -Y sign`; PROTOCOL.sshsig).
public struct SSHSignature: Equatable {
    /// What git signs versions and tags as.
    public static let gitNamespace = "git"
    static let begin = "-----BEGIN SSH SIGNATURE-----", end = "-----END SSH SIGNATURE-----"
    private static let magic = Data("SSHSIG".utf8)

    public let key: SSHPublicKey
    /// What the signature is for, so one made for a file can't pass for a version's.
    public let namespace: String
    let hash: String
    let signature: Data

    /// Reads the text between (and with) its BEGIN and END lines; nil if it isn't one.
    public init?(armored: String) {
        guard let start = armored.range(of: Self.begin), let stop = armored.range(of: Self.end), start.upperBound <= stop.lowerBound,
              let bytes = Data(base64Encoded: armored[start.upperBound..<stop.lowerBound].filter { !$0.isWhitespace }),
              bytes.starts(with: Self.magic)
        else { return nil }
        var reader = SSHReader(bytes.dropFirst(Self.magic.count))
        guard reader.number() == 1, let key = reader.data().flatMap({ SSHPublicKey(blob: $0) }), let namespace = reader.text(),
              reader.data() != nil, let hash = reader.text(), let signature = reader.data()
        else { return nil }
        self.key = key
        self.namespace = namespace
        self.hash = hash
        self.signature = signature
    }

    /// Whether it is its key's signature of `data` for `namespace`; nil if Zadur can't check this
    /// kind of key itself.
    public func verify(_ data: Data, namespace: String) -> Bool? {
        guard namespace == self.namespace, let signed = Self.signedBytes(data, namespace: namespace, hash: hash) else { return false }
        return key.verify(signature, for: signed)
    }

    /// What the key signs: the namespace and the content's checksum.
    fileprivate static func signedBytes(_ data: Data, namespace: String, hash: String) -> Data? {
        let digest: Data
        switch hash {
        case "sha512": digest = Data(SHA512.hash(data: data))
        case "sha256": digest = Data(SHA256.hash(data: data))
        default: return nil
        }
        return magic + SSHReader.string(namespace) + SSHReader.string("") + SSHReader.string(hash) + SSHReader.string(digest)
    }
}

/// A key of this device's that signs as `ssh-keygen` does, without it.
public struct SSHSigner {
    public let publicKey: SSHPublicKey
    private let key: Curve25519.Signing.PrivateKey

    public init(_ key: Curve25519.Signing.PrivateKey, comment: String) {
        self.key = key
        publicKey = SSHPublicKey(key.publicKey, comment: comment)
    }

    /// The signature as text with its BEGIN and END lines.
    public func sign(_ data: Data, namespace: String) throws -> String {
        let hash = "sha512"
        let signed = SSHSignature.signedBytes(data, namespace: namespace, hash: hash)!
        let signature = SSHReader.string(publicKey.type) + SSHReader.string(try key.signature(for: signed))
        let bytes = Data("SSHSIG".utf8) + SSHReader.number(1) + SSHReader.string(publicKey.blob) + SSHReader.string(namespace)
            + SSHReader.string("") + SSHReader.string(hash) + SSHReader.string(signature)
        return ([SSHSignature.begin] + bytes.base64EncodedString().chunked(70) + [SSHSignature.end]).joined(separator: "\n") + "\n"
    }
}

/// SSH's encoding: numbers of four bytes, and strings with their length in front.
private struct SSHReader {
    private var rest: Data

    init(_ data: some DataProtocol) { rest = Data(data) }

    mutating func number() -> Int? {
        guard rest.count >= 4 else { return nil }
        defer { rest = Data(rest.dropFirst(4)) }
        return rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
    }

    mutating func data() -> Data? {
        guard let length = number(), length <= rest.count else { return nil }
        defer { rest = Data(rest.dropFirst(length)) }
        return Data(rest.prefix(length))
    }

    mutating func text() -> String? { data().flatMap { String(data: $0, encoding: .utf8) } }

    static func number(_ value: Int) -> Data { Data((0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    static func string(_ data: Data) -> Data { number(data.count) + data }
    static func string(_ text: String) -> Data { string(Data(text.utf8)) }
}
