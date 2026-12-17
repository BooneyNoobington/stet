import XCTest
@testable import ZadurMobile

final class HostKeyTests: XCTestCase {
    func testAServerOnAnotherPortIsAnotherServer() throws {
        XCTAssertEqual(HostKeyStore.name(of: "git.example.org", at: "ssh://git@git.example.org:2222/ich/buch.git"), "[git.example.org]:2222")
        XCTAssertEqual(HostKeyStore.name(of: "git.example.org", at: "ssh://git@git.example.org/ich/buch.git"), "git.example.org")
        XCTAssertEqual(HostKeyStore.name(of: "git.example.org", at: "ssh://git@git.example.org:22/ich/buch.git"), "git.example.org")
        XCTAssertEqual(HostKeyStore.name(of: "git.example.org", at: "git@git.example.org:ich/buch.git"), "git.example.org")
        XCTAssertEqual(HostKeyStore.name(of: "::1", at: "ssh://git@[::1]:2222/buch.git"), "[::1]:2222")

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("known-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = HostKeyStore(url: file)
        XCTAssertTrue(store.trust(host: "git.example.org", fingerprint: "SHA256:eigener"))
        XCTAssertTrue(store.trust(host: "[git.example.org]:2222", fingerprint: "SHA256:gitea"))
        XCTAssertFalse(HostKeyStore(url: file).trust(host: "[git.example.org]:2222", fingerprint: "SHA256:anderer"))
        XCTAssertTrue(HostKeyStore(url: file).trust(host: "git.example.org", fingerprint: "SHA256:eigener"))
    }

    /// A server set up anew: its new key is refused until the writer takes it, and then only for
    /// that server (host and port).
    func testANewKeyIsTakenOnlyWhenAccepted() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("known-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(HostKeyStore(url: file).trust(host: "[git.example.org]:2222", fingerprint: "SHA256:alt"))
        XCTAssertTrue(HostKeyStore(url: file).trust(host: "git.example.org", fingerprint: "SHA256:eigener"))
        XCTAssertFalse(HostKeyStore(url: file).trust(host: "[git.example.org]:2222", fingerprint: "SHA256:neu"))

        HostKeyStore(url: file).replace(host: "[git.example.org]:2222", fingerprint: "SHA256:neu")
        XCTAssertTrue(HostKeyStore(url: file).trust(host: "[git.example.org]:2222", fingerprint: "SHA256:neu"))
        XCTAssertFalse(HostKeyStore(url: file).trust(host: "[git.example.org]:2222", fingerprint: "SHA256:alt"))
        XCTAssertTrue(HostKeyStore(url: file).trust(host: "git.example.org", fingerprint: "SHA256:eigener"), "the other server keeps its key")

        let changed = HostKeyChanged(server: "[git.example.org]:2222", known: "SHA256:alt", offered: "SHA256:neu")
        XCTAssertTrue(changed.explanation.contains("Neu: SHA256:neu"))
        XCTAssertTrue(changed.explanation.contains("Bisher: SHA256:alt"))
        XCTAssertEqual(changed.serverName, "git.example.org:2222")
        XCTAssertEqual(HostKeyChanged(server: "git.example.org", known: "", offered: "").serverName, "git.example.org")
    }

}
