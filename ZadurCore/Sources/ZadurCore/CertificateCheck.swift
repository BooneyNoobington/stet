import Foundation
import Network
import Security

// The Mac's git makes the connections, with its own idea of which certificates are good. When it
// refuses a server's, Zadur has a look for itself: this Mac may trust it after all (an authority
// in its keychain), or the writer may have agreed to it (`ServerCertificates`). git is then told
// the server's key, and talks to whoever holds that key and nobody else.

extension ServerEndpoint {
    /// "git.example.org", or "git.example.org:3000" off the usual port, as `ServerCertificates`
    /// keeps them.
    var serverName: String {
        let usual = switch kind {
        case .https: 443
        case .http: 80
        case .ssh: 22
        }
        return host.lowercased() + (port.map { $0 == usual ? "" : ":\($0)" } ?? "")
    }

    /// As git's settings name a server over HTTPS ("http.<this>.sslVerify").
    var configAddress: String { "https://\(host)\(port.map { ":\($0)" } ?? "")/" }
}

/// What a server shows on first contact.
enum CertificateProbe {
    struct Seen {
        let certificate: ServerCertificate
        /// This Mac trusts it by itself, for this host.
        let isTrusted: Bool
    }

    /// nil if the server doesn't answer, or not with a certificate that can be read. Tests use a
    /// stand-in for a server this Mac trusts.
    static var look: (ServerEndpoint) async -> Seen? = connect

    /// Only as far as the server's certificate: the connection is then ended, with nothing sent.
    static func connect(_ endpoint: ServerEndpoint) async -> Seen? {
        guard let port = UInt16(exactly: endpoint.port ?? 443).flatMap(NWEndpoint.Port.init(rawValue:)) else { return nil }
        let host = endpoint.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let queue = DispatchQueue(label: "Zadur certificate")
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_resumption_enabled(options.securityProtocolOptions, false)
        let once = Once<Seen>()
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trust, complete in
            let trust = sec_trust_copy_ref(trust).takeRetainedValue()
            SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
            let shown = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
                .flatMap { ServerCertificate(der: SecCertificateCopyData($0) as Data) }
            let seen = shown.map { Seen(certificate: $0, isTrusted: SecTrustEvaluateWithError(trust, nil)) }
            complete(false)
            once.finish(seen)
        }, queue)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: options))
        defer { connection.cancel() }
        return await withCheckedContinuation { continuation in
            once.begin(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .failed, .waiting, .cancelled: once.finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { once.finish(nil) }
        }
    }

    /// Whatever comes first counts.
    private final class Once<Value> {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value?, Never>?

        func begin(_ continuation: CheckedContinuation<Value?, Never>) { lock.withLock { self.continuation = continuation } }

        func finish(_ value: Value?) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: value)
        }
    }
}

extension Book {
    /// Runs a network command that talks to `addresses`.
    ///
    /// Throws `SyncError.untrustedCertificate` if an HTTPS server's certificate is one neither git
    /// nor this Mac nor the writer trusts. The server has then got neither a request nor a login.
    static func runNetwork(
        _ arguments: [String], with git: Git, addresses: [String], environment: [String: String]
    ) async throws -> Git.Output {
        let servers = addresses.compactMap(ServerEndpoint.parse).filter { $0.kind == .https }
        let known = ServerCertificates.store.known
        var keys: [String: String] = [:]
        for server in servers { keys[server.serverName] = known[server.serverName]?.certificate?.keyPin }

        func attempt() async throws -> Git.Output {
            var environment = environment
            for server in servers {
                guard let key = keys[server.serverName] else { continue }
                // Without the first, git would go by the authority, the names and the date; the
                // second holds whatever the first says, for this server's address only.
                let address = "http." + server.configAddress
                add([(address + ".sslVerify", "false"), (address + ".pinnedPubkey", key)], to: &environment)
            }
            return try await git.run(arguments, environment: environment, allowedStatus: Set(0...128))
        }

        let output = try await attempt()
        guard output.status != 0, SyncError.isAboutCertificate(output.stderr) else {
            if output.status == 0 {
                for server in servers where keys[server.serverName] == nil { ServerCertificates.trustedByDevice(for: server.serverName) }
            }
            return output
        }
        var goesOn = false
        for server in servers {
            guard let seen = await CertificateProbe.look(server) else { continue }
            let name = server.serverName, host = server.host
            if seen.isTrusted {
                ServerCertificates.trustedByDevice(for: name)
            } else {
                switch ServerCertificates.check(seen.certificate, for: name) {
                case .fine: break
                case .unknown:
                    throw SyncError.untrustedCertificate(UntrustedCertificate(server: name, host: host, certificate: seen.certificate, change: nil))
                case .changed(let before):
                    throw SyncError.untrustedCertificate(UntrustedCertificate(server: name, host: host, certificate: seen.certificate, change: .init(before: before)))
                }
            }
            keys[name] = seen.certificate.keyPin
            goesOn = true
        }
        return goesOn ? try await attempt() : output
    }

    /// Git settings for one command (not on the command line, where every program could read them).
    static func add(_ settings: [(key: String, value: String)], to environment: inout [String: String]) {
        var count = environment["GIT_CONFIG_COUNT"].flatMap { Int($0) } ?? 0
        for setting in settings {
            environment["GIT_CONFIG_KEY_\(count)"] = setting.key
            environment["GIT_CONFIG_VALUE_\(count)"] = setting.value
            count += 1
        }
        environment["GIT_CONFIG_COUNT"] = String(count)
    }
}
