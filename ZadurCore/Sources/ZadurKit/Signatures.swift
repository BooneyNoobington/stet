import Foundation
import Security

/// What's known about the signature on a version.
public struct SignatureInfo: Equatable, Sendable {
    public enum State: String, Sendable {
        /// Valid, by a known key.
        case good
        /// Valid, but by a key this book doesn't know (or, for OpenPGP, one without trust).
        case unknownKey
        /// Valid, but the key or certificate has expired or was revoked since.
        case expired
        /// Doesn't match: the version was changed after signing.
        case bad
        /// The tool or key needed to check it is missing on this device.
        case cannotCheck
        case unsigned
    }

    public let state: State
    /// SSH fingerprint, certificate or key ID.
    public let key: String
    public let signer: String
    public var isSigned: Bool { state != .unsigned }

    public init(state: State, key: String, signer: String) {
        self.state = state
        self.key = key
        self.signer = signer
    }

    public static let unsigned = SignatureInfo(state: .unsigned, key: "", signer: "")

    /// Checks a version's signature without any of the programs git uses for it: SSH keys against
    /// `knownKeys`, S/MIME certificates against the device's roots. (The Mac asks git itself,
    /// which knows OpenPGP too.)
    /// - Parameters:
    ///   - armored: the signature as the version carries it.
    ///   - payload: the version without its signature.
    ///   - date: when the version was made, for a certificate that has expired since.
    ///   - anchors: replaces the system's roots, for tests.
    public init(armored: String, payload: Data, knownKeys: [SSHPublicKey], date: Date, anchors: [SecCertificate]? = nil) {
        if armored.contains(SSHSignature.begin) {
            guard let signature = SSHSignature(armored: armored) else {
                self.init(state: .bad, key: "", signer: "")
                return
            }
            let key = signature.key.fingerprint
            let state: State = switch signature.verify(payload, namespace: SSHSignature.gitNamespace) {
            case true?: knownKeys.contains { $0.blob == signature.key.blob } ? .good : .unknownKey
            case false?: .bad
            case nil: .cannotCheck
            }
            self.init(state: state, key: key, signer: "")
        } else if armored.contains("-----BEGIN SIGNED MESSAGE-----") || armored.contains("-----BEGIN PKCS7-----") || armored.contains("-----BEGIN CMS-----") {
            self = Self.certificate(armored, payload, date, anchors)
        } else {
            self.init(state: .cannotCheck, key: "", signer: "")
        }
    }

    private static func certificate(_ armored: String, _ payload: Data, _ date: Date, _ anchors: [SecCertificate]?) -> SignatureInfo {
        let body = armored.split(whereSeparator: \.isNewline).filter { !$0.contains("-----") }.joined().filter { !$0.isWhitespace }
        guard let der = Data(base64Encoded: body), let signature = try? CMSSignature(Array(der)), let signer = signature.signers.first else {
            return SignatureInfo(state: .bad, key: "", signer: "")
        }
        let certificate: SecCertificate
        do {
            certificate = try signature.check(signer, over: Array(payload))
        } catch CMSSignature.Problem.unsupported {
            return SignatureInfo(state: .cannotCheck, key: "", signer: "")
        } catch CMSSignature.Problem.noCertificate {
            return SignatureInfo(state: .cannotCheck, key: "", signer: "")
        } catch {
            return SignatureInfo(state: .bad, key: "", signer: "")
        }
        // Its SHA-1, as smimesign (on the Mac) names a certificate.
        let key = (SecCertificateCopyData(certificate) as Data).sha1Hex
        let name = SecCertificateCopySubjectSummary(certificate) as String? ?? ""
        let policy = SecPolicyCreateBasicX509()
        let state: State = if signature.trust(in: certificate, policy: policy, at: nil, anchors: anchors).trusted {
            .good
        } else if signature.trust(in: certificate, policy: policy, at: date, anchors: anchors).trusted {
            .expired
        } else {
            .unknownKey
        }
        return SignatureInfo(state: state, key: key, signer: name)
    }

    /// For the Verlauf: who signed, and whether it holds. `labels`: the names of known keys.
    public func text(labels: [String: String]) -> String {
        let who = labels[key] ?? (signer.isEmpty || signer == "*" ? key : signer)
        return switch state {
        case .good: "Signiert – \(who)"
        case .unknownKey: "Signiert mit einem Schlüssel, den dieses Buch nicht kennt (\(key))"
        case .expired: "Signiert – \(who); der Schlüssel ist inzwischen abgelaufen"
        case .bad: "Die Signatur passt nicht: Diese Version wurde nach dem Signieren verändert."
        case .cannotCheck: "Signiert, aber auf diesem Gerät nicht prüfbar"
        case .unsigned: "Nicht signiert"
        }
    }
}

/// The SSH keys that sign a book, one file per key in `signers/` (so two devices adding theirs
/// never conflict). They let every device recognise the others' signatures.
public struct BookSigners {
    public static let folder = VersionMessage.signersFolder

    public struct Signer: Equatable {
        public let key: SSHPublicKey
        public var fingerprint: String { key.fingerprint }
        public var publicKey: String { key.key }
        /// The key's comment, e.g. "Zadur – Signatur – MacBook-Air".
        public var label: String { key.comment }
    }

    private let directory: URL

    public init(inBook url: URL) { directory = url.appendingPathComponent(Self.folder) }

    public func all() -> [Signer] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".pub") }.sorted().compactMap { file in
            (try? String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8))?
                .split(separator: "\n").first.flatMap { SSHPublicKey(line: $0) }.map(Signer.init)
        }
    }

    /// Adds a device's key if it isn't there yet. Returns true if added.
    @discardableResult
    public func add(_ key: SSHPublicKey, label: String) throws -> Bool {
        if all().contains(where: { $0.key.blob == key.blob }) { return false }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = key.fingerprint.replacingOccurrences(of: "SHA256:", with: "")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        try Data("\(key.key) \(label)\n".utf8).write(to: directory.appendingPathComponent("\(name.prefix(24)).pub"))
        return true
    }
}

/// A signature in a file of its own, for a proof.
public struct DetachedSignature {
    /// Files to put next to the signed file: the signature, the public key (if it has one).
    public let files: [(name: String, data: Data)]
    /// How to check it, for the proof's read-me (German, for people without Zadur).
    public let instructions: String

    /// Part of every signed proof, also of those from when Zadur was called Stet: never change it.
    public static let namespace = "stet-nachweis"

    public init(files: [(name: String, data: Data)], instructions: String) {
        self.files = files
        self.instructions = instructions
    }

    /// For a file called `name` that `key` signed as `namespace`.
    public init(sshSignature signature: Data, of name: String, by key: SSHPublicKey) {
        let keyFile = "Schlüssel.pub", allowedFile = "Schlüssel.allowed_signers"
        self.init(
            files: [(name + ".sig", signature), (keyFile, Data((key.line + "\n").utf8)), (allowedFile, Data("autor \(key.line)\n".utf8))],
            instructions: """
            Die Signatur (SSH-Schlüssel \(key.fingerprint)):
                 ssh-keygen -Y verify -f "\(allowedFile)" -I autor -n \(Self.namespace) -s "\(name).sig" < "\(name)"
               Es muss „Good "\(Self.namespace)" signature for autor“ erscheinen.
            """
        )
    }
}
