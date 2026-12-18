import Foundation
import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// Servers' certificates the device doesn't trust: read as openssl reads them, and remembered
/// once the writer agrees. Made here, for made-up servers.
final class ServerCertificateTests: TempDirTestCase {
    private var saved: ServerCertificateStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        saved = ServerCertificates.store
        ServerCertificates.store = MemoryServerCertificates()
    }

    override func tearDownWithError() throws {
        ServerCertificates.store = saved
        try super.tearDownWithError()
    }

    @discardableResult
    private func openssl(_ arguments: [String]) throws -> String {
        let result = try Tools.run(Tools.openssl, arguments, in: temp)
        XCTAssertEqual(result.status, 0, result.errors)
        return result.text
    }

    /// A self-signed certificate `<name>.pem`, with the key `<key>.key` (made if it isn't there).
    private func make(_ name: String, key: String? = nil, subject: String = "/CN=nas.local", names: String? = "DNS:nas.local,DNS:*.heim.example,IP:192.168.1.5,IP:fd00::5", days: Int = 365) throws -> ServerCertificate {
        let key = (key ?? name) + ".key"
        if !FileManager.default.fileExists(atPath: temp.appendingPathComponent(key).path) {
            try openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key])
        }
        let config = "[req]\ndistinguished_name = dn\n[dn]\n[own]\nbasicConstraints = critical,CA:true\n" + (names.map { "subjectAltName = \($0)\n" } ?? "")
        try Data(config.utf8).write(to: temp.appendingPathComponent("\(name).cnf"))
        try openssl(["req", "-x509", "-new", "-utf8", "-key", key, "-sha256", "-days", "\(days)", "-subj", subject, "-config", "\(name).cnf", "-extensions", "own", "-out", "\(name).pem"])
        return try read(name)
    }

    private func read(_ name: String) throws -> ServerCertificate {
        try openssl(["x509", "-in", "\(name).pem", "-outform", "DER", "-out", "\(name).der"])
        return try XCTUnwrap(ServerCertificate(der: Data(contentsOf: temp.appendingPathComponent("\(name).der"))))
    }

    func testItReadsWhatOpenSSLReads() throws {
        let certificate = try make("server", subject: "/O=Lenes Haus/CN=Bücher-Server")
        XCTAssertEqual(certificate.subject, "Bücher-Server")
        XCTAssertEqual(certificate.issuer, "Bücher-Server")
        XCTAssertTrue(certificate.isSelfIssued)
        XCTAssertEqual(certificate.names, ["nas.local", "*.heim.example", "192.168.1.5", "fd00::5"])
        XCTAssertEqual(try openssl(["x509", "-in", "server.pem", "-noout", "-fingerprint", "-sha256"]).trimmingCharacters(in: .newlines).components(separatedBy: "=").last,
                       certificate.fingerprint)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d HH:mm:ss yyyy 'GMT'"
        formatter.timeZone = TimeZone(identifier: "GMT")
        let end = try openssl(["x509", "-in", "server.pem", "-noout", "-enddate"]).trimmingCharacters(in: .newlines).components(separatedBy: "=").last ?? ""
        XCTAssertEqual(formatter.date(from: end.replacingOccurrences(of: "  ", with: " ")), certificate.validUntil)

        // Past 2049, the date is written in another way.
        XCTAssertGreaterThan(try make("lange", days: 20000).validUntil, Date(timeIntervalSinceNow: 19_000 * 86400))
        XCTAssertEqual(try make("ohne", names: nil).names, [])
        XCTAssertEqual(try make("haus", subject: "/O=Lenes Haus").subject, "Lenes Haus")
        XCTAssertLessThanOrEqual(try make("lang", subject: "/CN=" + String(repeating: "x", count: 64) + "/O=y").subject.count, 101)
    }

    func testMadeOutByAnAuthority() throws {
        _ = try make("stelle", subject: "/CN=Haus-CA")
        try openssl(["req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-keyout", "s.key", "-subj", "/CN=nas.local", "-config", "stelle.cnf", "-out", "s.csr"])
        try openssl(["x509", "-req", "-in", "s.csr", "-CA", "stelle.pem", "-CAkey", "stelle.key", "-set_serial", "7", "-days", "1", "-out", "s.pem"])
        let certificate = try read("s")
        XCTAssertEqual(certificate.issuer, "Haus-CA")
        XCTAssertEqual(certificate.subject, "nas.local")
        XCTAssertFalse(certificate.isSelfIssued)
    }

    func testWhatIsWrongWithIt() throws {
        let certificate = try make("server", days: 10)
        XCTAssertEqual(certificate.flaws(for: "nas.local"), [])
        XCTAssertEqual(certificate.flaws(for: "NAS.local"), [])
        XCTAssertEqual(certificate.flaws(for: "git.heim.example"), [])
        XCTAssertEqual(certificate.flaws(for: "192.168.1.5"), [])
        XCTAssertEqual(certificate.flaws(for: "[fd00:0::5]"), [])
        for other in ["nas", "x.nas.local", "heim.example", "a.b.heim.example", ".heim.example", "192.168.1.6", "fd00::6", ""] {
            XCTAssertEqual(certificate.flaws(for: other), [.otherName], other)
        }
        XCTAssertEqual(certificate.flaws(for: "nas.local", at: Date(timeIntervalSinceNow: 11 * 86400)), [.expired])
        XCTAssertEqual(certificate.flaws(for: "andere.example", at: Date(timeIntervalSinceNow: -2 * 86400)), [.notYetValid, .otherName])
    }

    /// Whatever a server sends, reading it ends well.
    func testBrokenCertificates() throws {
        let der = try make("server").der
        XCTAssertNil(ServerCertificate(der: Data()))
        XCTAssertNil(ServerCertificate(der: Data("<html>".utf8)))
        for length in stride(from: 0, to: der.count, by: 1) { XCTAssertNil(ServerCertificate(der: Data(der.prefix(length)))) }
        for index in der.indices {
            for value: UInt8 in [0x00, 0x7f, 0x80, 0xff] {
                var changed = der
                changed[index] = value
                _ = ServerCertificate(der: changed)?.flaws(for: "nas.local")
            }
        }
    }

    func testTheWritersWordCounts() throws {
        let first = try make("eins"), server = "nas.local:3000"
        XCTAssertEqual(ServerCertificates.check(first, for: server), .unknown)
        XCTAssertEqual(ServerCertificates.check(first, for: server), .unknown, "asking isn't agreeing")
        ServerCertificates.agree(to: first, for: server)
        XCTAssertEqual(ServerCertificates.check(first, for: server), .fine)
        XCTAssertEqual(ServerCertificates.check(first, for: "nas.local"), .unknown, "only this server")
        XCTAssertEqual(ServerCertificates.agreed.map(\.server), [server])

        // Renewed with the same key: whoever shows it is the same server.
        let renewed = try make("neu", key: "eins", days: 700)
        XCTAssertNotEqual(renewed.fingerprint, first.fingerprint)
        XCTAssertEqual(ServerCertificates.check(renewed, for: server), .fine)
        XCTAssertEqual(ServerCertificates.agreed.first?.certificate, renewed)

        // Another key, whatever else it says.
        let other = try make("zwei")
        XCTAssertEqual(ServerCertificates.check(other, for: server), .changed(from: renewed))
        XCTAssertEqual(ServerCertificates.check(renewed, for: server), .fine)
        ServerCertificates.agree(to: other, for: server)
        XCTAssertEqual(ServerCertificates.check(other, for: server), .fine)
        XCTAssertEqual(ServerCertificates.check(first, for: server), .changed(from: other))

        ServerCertificates.forget(server)
        XCTAssertEqual(ServerCertificates.check(other, for: server), .unknown)
    }

    /// A server the device trusted by itself doesn't pass for a private one met for the first
    /// time when its certificate is suddenly another (the sign-in page of a hotel's Wi-Fi).
    func testAServerTheDeviceTrusted() throws {
        let strange = try make("hotel"), server = "git.example.org"
        ServerCertificates.trustedByDevice(for: server)
        XCTAssertEqual(ServerCertificates.check(strange, for: server), .changed(from: nil))
        XCTAssertTrue(ServerCertificates.agreed.isEmpty)
        ServerCertificates.agree(to: strange, for: server)
        XCTAssertEqual(ServerCertificates.check(strange, for: server), .fine)
        // At home directly, on the way through a proxy with a public certificate: both stay good.
        ServerCertificates.trustedByDevice(for: server)
        XCTAssertEqual(ServerCertificates.check(strange, for: server), .fine)
    }

    func testTheyAreKept() throws {
        let name = "zadur-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let certificate = try make("server")
        DefaultsServerCertificates(defaults).remember(KnownCertificate(der: certificate.der), for: "nas.local")
        DefaultsServerCertificates(defaults).remember(KnownCertificate(der: nil), for: "git.example.org")
        let known = DefaultsServerCertificates(defaults).known
        XCTAssertEqual(known["nas.local"]?.certificate, certificate)
        XCTAssertEqual(known.count, 2)
        XCTAssertNil(known["git.example.org"]?.certificate)
        DefaultsServerCertificates(defaults).remember(nil, for: "nas.local")
        XCTAssertEqual(Array(DefaultsServerCertificates(defaults).known.keys), ["git.example.org"])
    }
}
