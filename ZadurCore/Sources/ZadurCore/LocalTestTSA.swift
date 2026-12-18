import Foundation
import Security

// MARK: - A local authority for tests

/// A timestamp authority on this Mac with a throwaway CA, for tests and the self-test: replies
/// come from `openssl ts -reply`, nothing leaves the machine.
public final class LocalTestTSA {
    public let folder: URL
    public let caCertificate: SecCertificate
    public var caPEM: URL { folder.appendingPathComponent("ca.pem") }

    public init(in folder: URL) throws {
        self.folder = folder
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = """
        [req]
        distinguished_name = dn
        prompt = no
        [dn]
        CN = Zadur Test CA
        [v3_ca]
        basicConstraints = critical,CA:true
        keyUsage = critical,keyCertSign,cRLSign
        subjectKeyIdentifier = hash
        [v3_tsa]
        basicConstraints = critical,CA:false
        keyUsage = critical,digitalSignature
        extendedKeyUsage = critical,timeStamping
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid
        [tsa]
        default_tsa = tsa_config
        [tsa_config]
        dir = \(folder.path)
        serial = $dir/serial
        signer_cert = $dir/tsa.pem
        certs = $dir/tsa.pem
        signer_key = $dir/tsa.key
        default_policy = 1.2.3.4.1
        digests = sha256
        accuracy = secs:1
        ordering = no
        tsa_name = yes
        ess_cert_id_chain = no

        """
        try Data(config.utf8).write(to: folder.appendingPathComponent("openssl.cnf"))
        try Data("01\n".utf8).write(to: folder.appendingPathComponent("serial"))
        let steps: [[String]] = [
            ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-days", "3650",
             "-config", "openssl.cnf", "-extensions", "v3_ca"],
            ["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "tsa.key", "-out", "tsa.csr", "-subj", "/CN=Zadur Test TSA"],
            ["x509", "-req", "-in", "tsa.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-out", "tsa.pem",
             "-days", "3650", "-sha256", "-extfile", "openssl.cnf", "-extensions", "v3_tsa"],
            ["x509", "-in", "ca.pem", "-outform", "DER", "-out", "ca.der"],
        ]
        for step in steps {
            let result = try Tools.run(Tools.openssl, step, in: folder)
            guard result.status == 0 else { throw TimestampError.invalid("Test-Dienst", result.errors) }
        }
        guard let der = fm.contents(atPath: folder.appendingPathComponent("ca.der").path),
              let certificate = SecCertificateCreateWithData(nil, der as CFData)
        else { throw TimestampError.invalid("Test-Dienst", "CA fehlt") }
        caCertificate = certificate
    }

    /// Answers a TimeStampReq.
    public func respond(_ query: Data) throws -> Data {
        let id = UUID().uuidString
        let queryURL = folder.appendingPathComponent("\(id).tsq"), replyURL = folder.appendingPathComponent("\(id).tsr")
        defer {
            try? FileManager.default.removeItem(at: queryURL)
            try? FileManager.default.removeItem(at: replyURL)
        }
        try query.write(to: queryURL)
        let result = try Tools.run(Tools.openssl, ["ts", "-reply", "-config", "openssl.cnf", "-queryfile", queryURL.path, "-out", replyURL.path], in: folder)
        guard result.status == 0, let reply = FileManager.default.contents(atPath: replyURL.path) else {
            throw TimestampError.unreachable("Test-Dienst", result.errors)
        }
        return reply
    }

    private let lock = NSLock()

    /// A client that talks to this authority (one request at a time: openssl keeps a serial file).
    public var client: TimestampClient {
        TimestampClient(transport: { [self] _, body in try respondSerially(body) }, anchors: [caCertificate])
    }

    private func respondSerially(_ query: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        return try respond(query)
    }
}
