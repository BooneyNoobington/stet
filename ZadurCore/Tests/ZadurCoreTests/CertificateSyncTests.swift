import Foundation
import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// HTTPS servers with a certificate of their own, with the Mac's git: nothing is sent before the
/// writer agrees, and then only to whoever holds that certificate's key. The server runs on this
/// Mac, with certificates made for the test; the keychain isn't touched.
final class CertificateSyncTests: TempDirTestCase {
    private var saved: (certificates: ServerCertificateStore, trust: ServerTrustStore, logins: LoginStore, look: (ServerEndpoint) async -> CertificateProbe.Seen?)!
    private var server: GitHTTPServer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        saved = (ServerCertificates.store, ServerTrust.store, ServerLogins.store, CertificateProbe.look)
        ServerCertificates.store = MemoryServerCertificates()
        ServerTrust.store = MemoryServerTrust()
        ServerLogins.store = MemoryLoginStore()
    }

    override func tearDownWithError() throws {
        server?.stop()
        (ServerCertificates.store, ServerTrust.store, ServerLogins.store, CertificateProbe.look) = saved
        try super.tearDownWithError()
    }

    private var serverName: String { "127.0.0.1:\(server.port)" }

    private func makeBook() async throws -> Book {
        try await Book.create(at: temp.appendingPathComponent("A/Buch.crea"), title: "Buch", author: "Test")
    }

    /// What Zadur has to ask about when it looks at the server.
    private func question(_ book: Book, file: StaticString = #filePath, line: UInt = #line) async throws -> UntrustedCertificate? {
        do {
            _ = try await book.checkRemote(server.address, login: GitHTTPServer.login)
            return nil
        } catch SyncError.untrustedCertificate(let untrusted) {
            return untrusted
        }
    }

    func testNothingIsSentBeforeTheWriterAgrees() async throws {
        let own = try makeCertificate("own", names: "IP:127.0.0.1")
        server = try GitHTTPServer(in: temp, certificate: "own")
        let book = try await makeBook()

        let asked = try await question(book)
        XCTAssertEqual(asked, UntrustedCertificate(server: serverName, host: "127.0.0.1", certificate: own, change: nil))
        XCTAssertEqual(asked?.certificate.flaws(for: "127.0.0.1"), [])
        let again = try await question(book)
        XCTAssertNotNil(again, "asking isn't agreeing")
        XCTAssertEqual(server.requests, [], "neither a request nor the login")

        ServerCertificates.agree(to: own, for: serverName)
        try await book.connect(to: server.address, device: "macA", login: GitHTTPServer.login)
        XCTAssertTrue(server.requests.contains { $0.hasSuffix(" login") })
        var scene = try book.readScene(book.manifest.sceneIDs[0])
        scene.body = "Vom ersten Mac.\n"
        try book.writeScene(scene)
        try await book.saveVersion()
        let result = try await book.sync(device: "macA")
        XCTAssertTrue(result.pushed)
        XCTAssertEqual(result.warnings, [])

        // Nothing about it in the book, which travels to other Macs.
        let config = try String(contentsOf: book.url.appendingPathComponent(".git/config"), encoding: .utf8).lowercased()
        XCTAssertFalse(config.contains("sslverify") || config.contains("pinned"))

        // A second Mac that hasn't agreed, and then has.
        ServerCertificates.forget(serverName)
        let place = temp.appendingPathComponent("B/Buch.crea")
        do {
            _ = try await Book.clone(from: server.address, to: place, login: GitHTTPServer.login)
            XCTFail("fetched without asking")
        } catch SyncError.untrustedCertificate(let untrusted) {
            XCTAssertEqual(untrusted.certificate, own)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
        ServerCertificates.agree(to: own, for: serverName)
        let other = try await Book.clone(from: server.address, to: place, login: GitHTTPServer.login)
        XCTAssertEqual(try other.readScene(other.manifest.sceneIDs[0]).body, "Vom ersten Mac.\n")
    }

    func testAnotherCertificateLaterOn() async throws {
        let own = try makeCertificate("own", names: "IP:127.0.0.1")
        server = try GitHTTPServer(in: temp, certificate: "own")
        let book = try await makeBook()
        ServerCertificates.agree(to: own, for: serverName)
        try await book.connect(to: server.address, device: "macA", login: GitHTTPServer.login)

        // Renewed, with the same key: the same server.
        try makeCertificate("renewed", key: "own", names: "IP:127.0.0.1", days: 700)
        try server.restart(certificate: "renewed")
        _ = try await book.sync(device: "macA")
        XCTAssertFalse(server.requests.isEmpty)

        // Someone else's, also while syncing: nothing is sent.
        let strange = try makeCertificate("strange", names: "IP:127.0.0.1")
        try server.restart(certificate: "strange")
        do {
            _ = try await book.sync(device: "macA", integrate: false)
            XCTFail("synced with a stranger")
        } catch SyncError.untrustedCertificate(let untrusted) {
            XCTAssertEqual(untrusted.certificate, strange)
            XCTAssertEqual(untrusted.change, .init(before: own))
        }
        XCTAssertEqual(server.requests, [])
    }

    /// Reached by an address it doesn't name, as at home: the writer's call, and for that address only.
    func testForAnotherName() async throws {
        try makeCertificate("own")
        server = try GitHTTPServer(in: temp, certificate: "own")
        let book = try await makeBook()
        let asked = try await question(book)
        XCTAssertEqual(asked?.certificate.flaws(for: "127.0.0.1"), [.otherName])
        ServerCertificates.agree(to: try XCTUnwrap(asked?.certificate), for: serverName)
        let check = try await book.checkRemote(server.address, login: GitHTTPServer.login)
        XCTAssertEqual(check, .empty)
        do {
            _ = try await book.checkRemote(server.address.replacingOccurrences(of: "127.0.0.1", with: "localhost"), login: GitHTTPServer.login)
            XCTFail("agreed to for another address")
        } catch SyncError.untrustedCertificate(let untrusted) {
            XCTAssertEqual(untrusted.server, "localhost:\(server.port)")
        }
    }

    /// At home, servers are often reached by an address alone.
    func testAnIPv6Address() async throws {
        let own = try makeCertificate("own", names: "IP:::1")
        server = try GitHTTPServer(in: temp, certificate: "own", host: "::1")
        let book = try await makeBook()
        let found = try await question(book)
        let asked = try XCTUnwrap(found)
        XCTAssertEqual(asked.certificate, own)
        XCTAssertEqual(asked.server, "[::1]:\(server.port)")
        XCTAssertEqual(asked.certificate.flaws(for: asked.host), [])
        ServerCertificates.agree(to: asked.certificate, for: asked.server)
        let check = try await book.checkRemote(server.address, login: GitHTTPServer.login)
        XCTAssertEqual(check, .empty)
    }

    func testOneTheMacTrustedBefore() async throws {
        try makeCertificate("hotel", names: "DNS:wlan.hotel.example")
        server = try GitHTTPServer(in: temp, certificate: "hotel")
        ServerCertificates.trustedByDevice(for: serverName)
        let asked = try await question(try await makeBook())
        XCTAssertEqual(asked?.change, .init(before: nil))
        XCTAssertEqual(server.requests, [])
    }

    /// git refuses it, but this Mac trusts it (an authority in the keychain): no question. Also
    /// after the writer had agreed to the one before, as when a server gets a public certificate.
    func testOneTheMacTrustsByItself() async throws {
        let first = try makeCertificate("first", names: "IP:127.0.0.1")
        server = try GitHTTPServer(in: temp, certificate: "first")
        CertificateProbe.look = { endpoint in
            await CertificateProbe.connect(endpoint).map { .init(certificate: $0.certificate, isTrusted: true) }
        }
        let book = try await makeBook()
        let check = try await book.checkRemote(server.address, login: GitHTTPServer.login)
        XCTAssertEqual(check, .empty)
        XCTAssertTrue(ServerCertificates.agreed.isEmpty, "the writer wasn't asked")

        ServerCertificates.agree(to: first, for: serverName)
        try makeCertificate("second", names: "IP:127.0.0.1")
        try server.restart(certificate: "second")
        let later = try await book.checkRemote(server.address, login: GitHTTPServer.login)
        XCTAssertEqual(later, .empty)
        XCTAssertEqual(ServerCertificates.agreed.map(\.certificate), [first], "what was agreed to stays")
    }

    func testLookingAtAServer() async throws {
        let own = try makeCertificate("own", names: "IP:127.0.0.1")
        server = try GitHTTPServer(in: temp, certificate: "own")
        let endpoint = try XCTUnwrap(ServerEndpoint.parse(server.address))
        let seen = await CertificateProbe.connect(endpoint)
        XCTAssertEqual(seen?.certificate, own)
        XCTAssertEqual(seen?.isTrusted, false)
        server.stop()
        let gone = await CertificateProbe.connect(endpoint)
        XCTAssertNil(gone)
    }

    func testNames() throws {
        let name = { ServerEndpoint.parse($0)?.serverName }
        XCTAssertEqual(name("https://lene@Git.Example.org/buch.git"), "git.example.org")
        XCTAssertEqual(name("https://git.example.org:443/buch.git"), "git.example.org")
        XCTAssertEqual(name("https://nas.local:3000/buch.git"), "nas.local:3000")
        XCTAssertTrue(SyncError.isAboutCertificate("fatal: unable to access 'https://x/': SSL certificate problem: self signed certificate"))
        XCTAssertTrue(SyncError.isAboutCertificate("SSL: public key does not match pinned public key"))
        XCTAssertFalse(SyncError.isAboutCertificate("fatal: unable to access 'https://x/zertifikat.git/': Could not resolve host: x"))
    }
}
