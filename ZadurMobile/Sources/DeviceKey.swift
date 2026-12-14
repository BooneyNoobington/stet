import CryptoKit
import Foundation
import Security

/// This device's SSH key: made on the device (P-256, as libssh2 with mbedTLS has no Ed25519),
/// kept in the app's keychain, never leaving it except as the public half the writer adds to
/// their server (Gitea: Settings › SSH keys).
enum DeviceKey {
    private static let service = "io.github.booneynoobington.zadur.mobile.ssh"
    private static let account = "device-key-p256"

    struct Key {
        let privatePEM: String
        let publicOpenSSH: String
    }

    /// The device's key; made and stored on first use.
    static func load() throws -> Key {
        if let data = read(), let key = try? P256.Signing.PrivateKey(rawRepresentation: data) {
            return describe(key)
        }
        let key = P256.Signing.PrivateKey()
        try store(key.rawRepresentation)
        return describe(key)
    }

    static func reset() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
    }

    private static func describe(_ key: P256.Signing.PrivateKey) -> Key {
        // OpenSSH public key: string "ecdsa-sha2-nistp256", string "nistp256", string Q (0x04 ‖ X ‖ Y).
        func sshString(_ data: Data) -> Data {
            var length = UInt32(data.count).bigEndian
            return Data(bytes: &length, count: 4) + data
        }
        let blob = sshString(Data("ecdsa-sha2-nistp256".utf8)) + sshString(Data("nistp256".utf8)) + sshString(key.publicKey.x963Representation)
        return Key(privatePEM: key.pemRepresentation, publicOpenSSH: "ecdsa-sha2-nistp256 \(blob.base64EncodedString()) zadur-mobile")
    }

    private static func read() -> Data? {
        var result: CFTypeRef?
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func store(_ data: Data) throws {
        let item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecValueData: data,
            // Not in iCloud Keychain or backups to other devices: each device has its own key.
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Schlüsselbund: \(status)"])
        }
    }
}
