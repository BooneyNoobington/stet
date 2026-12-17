import Foundation
import Security

/// A name and a password (or an access token) for a server reached over HTTPS, as Gitea takes
/// them: an easier start than an SSH key for someone who only wants their book on the server.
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

/// The server's TLS certificate isn't one this device trusts (expired, for another name, or
/// issued by the server itself).
struct UntrustedCertificate: Error, LocalizedError {
    let host: String
    var errorDescription: String? {
        "Das Zertifikat von \(host) ist nicht vertrauenswürdig. Stellt der Server es selbst aus, muss es erst als Profil auf diesem Gerät installiert und unter Einstellungen › Allgemein › Info › Zertifikatsvertrauenseinstellungen freigegeben werden."
    }
}

/// The server's SSH key isn't the one this device met there before (`HostKeyStore`). Fine if
/// the server was set up anew; otherwise someone may sit between device and server. The writer
/// decides (`AppModel.acceptChangedHostKey`), having compared the new key with the one the
/// server's keeper names.
struct HostKeyChanged: Error, LocalizedError, Identifiable, Equatable {
    /// As `HostKeyStore` stores it: `host`, or `[host]:port`.
    let server: String
    let known: String
    let offered: String
    var id: String { server + offered }

    /// `host:port` for `[host]:port`, as the writer writes an address.
    var serverName: String {
        guard server.hasPrefix("["), let close = server.firstIndex(of: "]") else { return server }
        return String(server[server.index(after: server.startIndex)..<close]) + server[server.index(after: close)...]
    }

    var errorDescription: String? { "„\(serverName)“ meldet sich mit einem anderen Schlüssel als bisher." }

    var explanation: String {
        """
        „\(serverName)“ meldet sich mit einem anderen Schlüssel als bisher. Das ist in Ordnung, wenn der Server neu eingerichtet wurde. Sonst könnte sich jemand dazwischengeschaltet haben. Dann nimm den Schlüssel nicht an und frag die Person, die den Server betreut.

        Neu: \(offered)
        Bisher: \(known)
        """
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
