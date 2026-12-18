import CryptoKit
import Foundation
import Security
import ZadurKit

/// Where this device's signing key is kept: the keychain, or memory in tests.
protocol SigningKeyStore {
    func load() throws -> Data?
    func save(_ key: Data) throws
}

/// The key stays on this device: not in iCloud, not in a backup another device could restore.
/// The other devices know it by its public half, in the book's `signers/`.
struct KeychainSigningKey: SigningKeyStore {
    private let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "io.github.booneynoobington.zadur.mobile.signing",
        kSecAttrAccount: "ed25519",
    ]

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Schlüsselbund: \(text)"])
    }

    func load() throws -> Data? {
        var query = query
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }

    func save(_ key: Data) throws {
        var item = query
        item[kSecValueData] = key
        item[kSecAttrLabel] = "Zadur: Signatur"
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        try check(SecItemAdd(item as CFDictionary, nil))
    }
}

/// Signs versions and milestones on this device, as `Signing` does on the Mac, with CryptoKit in
/// place of ssh-keygen. Snapshots and notes are never signed.
enum DeviceSigning {
    /// What signs versions now; nil: they aren't signed. Set by the app (`ProofSettings`), read
    /// where versions are made, on the git queue.
    static var current: SSHSigner? {
        get { lock.withLock { signer } }
        set { lock.withLock { signer = newValue } }
    }
    /// Told, on any thread, when something had to be saved without a signature.
    static var onFailure: ((String) -> Void)? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    private static let lock = NSLock()
    private static var signer: SSHSigner?
    private static var failure: ((String) -> Void)?

    /// This device's key, made the first time.
    static func key(in store: SigningKeyStore, device: String) throws -> SSHSigner {
        let key: Curve25519.Signing.PrivateKey
        if let data = try store.load() {
            key = try Curve25519.Signing.PrivateKey(rawRepresentation: data)
        } else {
            key = Curve25519.Signing.PrivateKey()
            try store.save(key.rawRepresentation)
        }
        return SSHSigner(key, comment: "Zadur – Signatur – \(device)")
    }

    /// The signature for a version or a tag (its content without one); nil if it's to be saved
    /// without: a problem with the key never costs a version.
    static func signature(for content: Data) -> String? {
        guard let signer = current else { return nil }
        do {
            return try signer.sign(content, namespace: SSHSignature.gitNamespace)
        } catch {
            onFailure?(error.localizedDescription)
            return nil
        }
    }

    /// Puts this device's public key into a book that is about to get a version, so the other
    /// devices recognise the signature. True if it was new there.
    static func register(inBook url: URL) -> Bool {
        guard let key = current?.publicKey else { return false }
        return (try? BookSigners(inBook: url).add(key, label: key.comment)) ?? false
    }
}
