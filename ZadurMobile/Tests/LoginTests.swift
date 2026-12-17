import XCTest
@testable import ZadurMobile
import ZadurKit

/// Name and password or token for HTTPS servers: kept per server, and the server's answers told
/// apart (no login, refused, untrusted certificate).
final class LoginTests: XCTestCase {
    private let address = "https://zadur-test.invalid/ich/buch.git"

    override func tearDown() {
        ServerLogins.remove(for: address)
        ServerLogins.remove(for: "https://zadur-test.invalid:3000/x.git")
        ServerLogins.remove(for: "http://zadur-test.invalid/x.git")
    }

    func testAddressesAndServers() {
        XCTAssertEqual(ServerLogins.server(of: "https://Git.Example.org/ich/buch.git"), .init(secure: true, host: "git.example.org", port: 443))
        XCTAssertEqual(ServerLogins.server(of: " https://git.example.org:3000/ich/buch.git "), .init(secure: true, host: "git.example.org", port: 3000))
        XCTAssertEqual(ServerLogins.server(of: "http://nas.local/buch.git")?.port, 80)
        XCTAssertEqual(ServerLogins.server(of: "https://git.example.org/ich/buch.git")?.name, "git.example.org")
        XCTAssertEqual(ServerLogins.server(of: "https://git.example.org:3000/ich/buch.git")?.name, "git.example.org:3000")
        XCTAssertNil(ServerLogins.server(of: "ssh://git@git.example.org:2222/ich/buch.git"))
        XCTAssertNil(ServerLogins.server(of: "git@git.example.org:ich/buch.git"))
        XCTAssertNil(ServerLogins.server(of: "git://localhost/buch.crea"))
        XCTAssertNil(ServerLogins.server(of: ""))

        XCTAssertTrue(ServerSheet.isSSH("ssh://git@git.example.org:2222/ich/buch.git"))
        XCTAssertTrue(ServerSheet.isSSH("git@git.example.org:ich/buch.git"))
        XCTAssertFalse(ServerSheet.isSSH("https://git.example.org/ich/buch.git"))
        XCTAssertFalse(ServerSheet.isSSH("https://name@git.example.org:3000/ich/buch.git"))
        XCTAssertFalse(ServerSheet.isSSH(""))
    }

    /// Zadur mobile has no SSH: a book that came over SSH is offered the same server over HTTPS.
    func testTheHTTPSAddressOfAnSSHBook() {
        XCTAssertEqual(ServerSheet.httpsAddress(for: "ssh://git@git.example.org:2222/ich/buch.git"), "https://git.example.org/ich/buch.git")
        XCTAssertEqual(ServerSheet.httpsAddress(for: "git@git.example.org:ich/buch.git"), "https://git.example.org/ich/buch.git")
        XCTAssertEqual(ServerSheet.httpsAddress(for: " git@nas.local:/srv/git/buch.git "), "https://nas.local/srv/git/buch.git")
        XCTAssertEqual(ServerSheet.httpsAddress(for: "ssh://git@[fd00::1]:2222/ich/buch.git"), "https://[fd00::1]/ich/buch.git")
    }

    func testALoginIsKeptPerServer() throws {
        XCTAssertNil(ServerLogins.login(for: address))
        try ServerLogins.save(ServerLogin(name: "lene", password: "token-1"), for: address)
        // Every book on that server uses it…
        XCTAssertEqual(ServerLogins.login(for: "https://zadur-test.invalid/andere/geschichte.git"), ServerLogin(name: "lene", password: "token-1"))
        // …but not another port or plain HTTP.
        XCTAssertNil(ServerLogins.login(for: "https://zadur-test.invalid:3000/x.git"))
        XCTAssertNil(ServerLogins.login(for: "http://zadur-test.invalid/x.git"))
        XCTAssertNil(ServerLogins.login(for: "ssh://git@zadur-test.invalid/x.git"))

        try ServerLogins.save(ServerLogin(name: "lene", password: "token-2"), for: address)
        XCTAssertEqual(ServerLogins.login(for: address)?.password, "token-2")
        ServerLogins.remove(for: address)
        XCTAssertNil(ServerLogins.login(for: address))
    }

    /// Against the HTTPS test server (`ZadurMobile/TestServer/start-servers.sh` after
    /// `make-certificate.sh`, its authority trusted in this simulator); skipped without it.
    func testTheServerSaysWhatIsWrong() throws {
        let address = "https://localhost:8443/sample.crea"
        func clone(_ login: ServerLogin?) throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("login-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let context = RemoteContext(credentials: GitCredentials(userName: login?.name, password: login?.password))
            _ = try GitRepository.clone(from: address, to: folder, context: context)
            XCTAssertNoThrow(try MobileBook(url: folder))
        }
        do {
            try clone(nil)
            XCTFail("The test server wants a login")
        } catch let error as LoginError {
            XCTAssertEqual(error.problem, .missing)
            XCTAssertEqual(error.server, "localhost:8443")
        } catch is UntrustedCertificate {
            throw XCTSkip("Test certificate not trusted here: xcrun simctl keychain <simulator> add-root-cert <tls>/authority.pem")
        } catch {
            throw XCTSkip("No HTTPS test server on localhost:8443 (\(error.localizedDescription))")
        }
        XCTAssertThrowsError(try clone(ServerLogin(name: "schreiber", password: "falsch"))) { error in
            XCTAssertEqual((error as? LoginError)?.problem, .refused)
        }
        try clone(ServerLogin(name: "schreiber", password: "test-token-123"))
    }
}
