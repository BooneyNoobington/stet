import Foundation
import Security
import ZadurKit

/// A name and a password (or an access token) for a server reached over HTTPS, as Gitea takes
/// them. Zadur mobile syncs only over HTTP(S), so this is how it logs in.
struct ServerLogin: Equatable {
    var name: String
    var password: String
}

/// Logins in the app's keychain, one per server (scheme, host and port), as git's own credential
/// helpers keep them: every book on that server uses it.
enum ServerLogins {
    /// The server an HTTP or HTTPS address points at.
    struct Server: Equatable {
        let secure: Bool
        let host: String
        let port: Int

        /// "git.example.org", or "git.example.org:3000" off the usual port.
        var name: String { port == (secure ? 443 : 80) ? host : "\(host):\(port)" }
    }

    /// nil for SSH, git:// and anything that isn't an address.
    static func server(of address: String) -> Server? {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host, !host.isEmpty else { return nil }
        let secure = scheme == "https"
        return Server(secure: secure, host: host.lowercased(), port: parts.port ?? (secure ? 443 : 80))
    }

    static func login(for address: String) -> ServerLogin? {
        guard let server = server(of: address) else { return nil }
        var query = self.query(server)
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [CFString: Any],
              let data = item[kSecValueData] as? Data, let password = String(data: data, encoding: .utf8) else { return nil }
        return ServerLogin(name: item[kSecAttrAccount] as? String ?? "", password: password)
    }

    /// Replaces what is kept for that server.
    static func save(_ login: ServerLogin, for address: String) throws {
        guard let server = server(of: address) else { return }
        SecItemDelete(query(server) as CFDictionary)
        var item = query(server)
        item[kSecAttrAccount] = login.name
        item[kSecValueData] = Data(login.password.utf8)
        item[kSecAttrLabel] = "Zadur: \(server.name)"
        // Not in iCloud Keychain; in a backup only if it is encrypted, as Apple handles passwords.
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Schlüsselbund: \(status)"])
        }
    }

    static func remove(for address: String) {
        guard let server = server(of: address) else { return }
        SecItemDelete(query(server) as CFDictionary)
    }

    private static func query(_ server: Server) -> [CFString: Any] {
        [
            kSecClass: kSecClassInternetPassword,
            kSecAttrServer: server.host,
            kSecAttrPort: server.port,
            kSecAttrProtocol: server.secure ? kSecAttrProtocolHTTPS : kSecAttrProtocolHTTP,
        ]
    }
}

/// The server's TLS certificate isn't one this device trusts (made out by the server itself or
/// by an authority of its own, expired, for another name), and the writer hasn't agreed to it.
struct UntrustedCertificate: Error, LocalizedError, Identifiable, Equatable {
    /// The server used to show another certificate: the one the writer agreed to, or (nil) one
    /// this device trusted by itself.
    struct Change: Equatable { let before: ServerCertificate? }

    /// As `ServerLogins.Server.name` says it.
    let server: String
    /// Without the port, as the certificate would name it.
    let host: String
    let certificate: ServerCertificate
    /// nil: the first time this device meets the server.
    let change: Change?
    var id: String { server + certificate.fingerprint }

    var errorDescription: String? {
        change == nil
            ? "Dieses Gerät kennt das Zertifikat von \(server) noch nicht."
            : "\(server) weist sich mit einem anderen Zertifikat aus als bisher."
    }
}

/// The server didn't answer, or there's no way to it from where the device is.
struct ServerUnreachable: Error, LocalizedError {
    let server: String
    /// libgit2's words, for the log.
    let detail: String
    var errorDescription: String? {
        "\(server) ist gerade nicht zu erreichen. Ist das Gerät im richtigen Netz, und läuft der Server?"
    }
}

/// What an HTTP server says no to after the login.
enum ServerRefusal: Error, LocalizedError {
    case forbidden(server: String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .forbidden(let server): "\(server) erlaubt das diesem Konto nicht. Darf es in dieses Repository schreiben, und darf das Zugriffstoken in Repositorys schreiben?"
        case .notFound: "Unter dieser Adresse gibt es kein Repository. Stimmt die Adresse?"
        }
    }
}

/// The server wants a login this device doesn't have, or refused the one it gave.
struct LoginError: Error, LocalizedError {
    enum Problem { case missing, refused }
    let problem: Problem
    /// As `ServerLogins.Server.name` says it.
    let server: String

    var errorDescription: String? {
        switch problem {
        case .missing: "\(server) will eine Anmeldung: Name und Passwort oder Zugriffstoken."
        case .refused: "\(server) hat die Anmeldung abgelehnt. Stimmen Name und Passwort oder Zugriffstoken?"
        }
    }
}
