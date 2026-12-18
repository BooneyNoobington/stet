import Foundation
import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// A git server like Gitea on this Mac (127.0.0.1 or ::1), over HTTP or (with a certificate) HTTPS. It wants the
/// login "autorin" / "Lichtung-42" and has one empty repository, "buch.git".
final class GitHTTPServer {
    static let login = ServerLogin(user: "autorin", password: "Lichtung-42")

    private let folder: URL
    private let log: URL
    private var process: Process?
    private let ended = DispatchSemaphore(value: 0)
    private let host: String
    private(set) var port = 0
    private var scheme = "http"

    var address: String { "\(scheme)://\(host.contains(":") ? "[\(host)]" : host):\(port)/buch.git" }

    /// The requests since the server was started, "GET /buch.git/info/refs?… login" or "… -".
    var requests: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// `certificate`: the name `makeCertificate` gave it.
    init(in folder: URL, certificate: String? = nil, host: String = "127.0.0.1") throws {
        self.folder = folder
        self.host = host
        log = folder.appendingPathComponent("requests.log")
        let root = folder.appendingPathComponent("http")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(Self.script.utf8).write(to: folder.appendingPathComponent("server.py"))
        _ = try Tools.run(Git.executable, ["init", "--quiet", "--bare", "--initial-branch=main", root.appendingPathComponent("buch.git").path])
        try start(certificate)
    }

    /// The same server (and port) with another certificate.
    func restart(certificate: String) throws {
        stop()
        try start(certificate)
    }

    func stop() {
        guard let process else { return }
        process.terminate()
        // Not waitUntilExit: it can wait forever on the threads async tests run on.
        ended.wait()
        self.process = nil
    }

    private func start(_ certificate: String?) throws {
        try? FileManager.default.removeItem(at: log)
        scheme = certificate == nil ? "http" : "https"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", folder.appendingPathComponent("server.py").path, folder.appendingPathComponent("http").path,
                             Self.login.user, Self.login.password, log.path, host, String(port)]
            + (certificate.map { [folder.appendingPathComponent($0 + ".pem").path, folder.appendingPathComponent($0 + ".key").path] } ?? [])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [ended] _ in ended.signal() }
        try process.run()
        self.process = process
        var line = Data()
        while !line.contains(0x0a) {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            line.append(chunk)
        }
        port = try XCTUnwrap(Int(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), "the test server didn't start")
    }

    private static let script = #"""
    import base64, http.server, os, socket, ssl, subprocess, sys
    root, user, password, log, host, port = sys.argv[1:7]
    expected = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()

    class Handler(http.server.BaseHTTPRequestHandler):
        def git(self):
            with open(log, "a") as file:
                file.write(f"{self.command} {self.path} {'login' if self.headers.get('Authorization') else '-'}\n")
            if self.headers.get("Authorization") != expected:
                self.send_response(401)
                self.send_header("WWW-Authenticate", 'Basic realm="Zadur test"')
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            path, _, query = self.path.partition("?")
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            env = dict(os.environ, GIT_PROJECT_ROOT=root, GIT_HTTP_EXPORT_ALL="1", REMOTE_USER=user,
                       REQUEST_METHOD=self.command, PATH_INFO=path, QUERY_STRING=query,
                       CONTENT_TYPE=self.headers.get("Content-Type", ""), CONTENT_LENGTH=str(len(body)))
            if self.headers.get("Content-Encoding"):
                env["HTTP_CONTENT_ENCODING"] = self.headers.get("Content-Encoding")
            out = subprocess.run(["git", "http-backend"], input=body, env=env, capture_output=True).stdout
            head, _, rest = out.partition(b"\r\n\r\n")
            if not rest:
                head, _, rest = out.partition(b"\n\n")
            status, headers = 200, []
            for line in head.decode().splitlines():
                key, _, value = line.partition(":")
                if key.lower() == "status":
                    status = int(value.split()[0])
                elif key:
                    headers.append((key, value.strip()))
            self.send_response(status)
            for key, value in headers:
                self.send_header(key, value)
            self.send_header("Content-Length", str(len(rest)))
            self.end_headers()
            self.wfile.write(rest)

        do_GET = git
        do_POST = git

        def log_message(self, *args):
            pass

    http.server.ThreadingHTTPServer.address_family = socket.AF_INET6 if ":" in host else socket.AF_INET
    server = http.server.ThreadingHTTPServer((host, int(port)), Handler)
    if len(sys.argv) > 7:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(sys.argv[7], sys.argv[8])
        server.socket = context.wrap_socket(server.socket, server_side=True)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """#
}

// MARK: - Certificates, made with openssl

extension TempDirTestCase {
    @discardableResult
    func openssl(_ arguments: [String]) throws -> String {
        let result = try Tools.run(Tools.openssl, arguments, in: temp)
        XCTAssertEqual(result.status, 0, result.errors)
        return result.text
    }

    /// A self-signed certificate `<name>.pem` with the key `<name>.key`: a new one, or `key`'s.
    @discardableResult
    func makeCertificate(
        _ name: String, key: String? = nil, subject: String = "/CN=nas.local",
        names: String? = "DNS:nas.local,DNS:*.heim.example,IP:192.168.1.5,IP:fd00::5", days: Int = 365
    ) throws -> ServerCertificate {
        if let key {
            try FileManager.default.copyItem(at: temp.appendingPathComponent(key + ".key"), to: temp.appendingPathComponent(name + ".key"))
        } else {
            try openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", name + ".key"])
        }
        let config = "[req]\ndistinguished_name = dn\n[dn]\n[own]\nbasicConstraints = critical,CA:true\n" + (names.map { "subjectAltName = \($0)\n" } ?? "")
        try Data(config.utf8).write(to: temp.appendingPathComponent("\(name).cnf"))
        try openssl(["req", "-x509", "-new", "-utf8", "-key", name + ".key", "-sha256", "-days", "\(days)", "-subj", subject, "-config", "\(name).cnf", "-extensions", "own", "-out", "\(name).pem"])
        return try readCertificate(name)
    }

    func readCertificate(_ name: String) throws -> ServerCertificate {
        try openssl(["x509", "-in", "\(name).pem", "-outform", "DER", "-out", "\(name).der"])
        return try XCTUnwrap(ServerCertificate(der: Data(contentsOf: temp.appendingPathComponent("\(name).der"))))
    }
}
