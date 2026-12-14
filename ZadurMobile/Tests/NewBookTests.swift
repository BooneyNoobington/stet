import XCTest
@testable import ZadurMobile

/// A book started on the phone, without a server, and given one later.
final class NewBookTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("neu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func newBook(_ name: String = "Sommer", title: String = "Ein Sommer am See") throws -> MobileBook {
        try MobileBook.create(at: folder.appendingPathComponent("\(name).crea"), title: title, author: author)
    }

    /// An empty server, as Gitea makes one without README.
    private func server(_ name: String = "server") throws -> URL {
        let url = folder.appendingPathComponent("\(name).git")
        _ = try GitRepository.create(at: url, bare: true)
        return url
    }

    private func write(_ book: MobileBook, _ text: String) throws {
        var scene = try book.readScene(XCTUnwrap(book.manifest.sceneIDs.first))
        scene.body = text
        try book.writeScene(scene)
    }

    func testANewBookIsMadeAsOnTheMac() throws {
        let book = try newBook()
        XCTAssertEqual(book.title, "Ein Sommer am See")
        XCTAssertEqual(book.manifest.authors, ["Lene Test"])
        XCTAssertEqual(book.manifest.chapters.map(\.title), ["Kapitel 1"])
        XCTAssertEqual(book.manifest.sceneIDs.count, 1)
        XCTAssertEqual(try book.readScene(XCTUnwrap(book.manifest.sceneIDs.first)).body, "")
        XCTAssertEqual(try String(contentsOf: book.url.appendingPathComponent(".gitignore"), encoding: .utf8), Manifest.gitignore)
        XCTAssertNil(book.server)
        XCTAssertEqual(book.repository.currentBranch, "main")
        XCTAssertEqual(try book.repository.changedPaths(), [])
        let versions = try book.repository.log()
        XCTAssertEqual(versions.map(\.message), ["Neues Buch „Ein Sommer am See“ angelegt\n\nCrea-Words: 0\n"])
        XCTAssertEqual(versions.first?.email, "lene@example.com")
    }

    func testVersionsWithoutAServer() throws {
        let book = try newBook()
        try write(book, "Es war der erste warme Tag.\n")
        XCTAssertEqual(try book.saveVersion(author: author)?.wordsDelta, 6)
        XCTAssertEqual(try book.repository.log().count, 2)
        // Opened again, as after the app's end.
        XCTAssertEqual(try MobileBook(url: book.url).totalWords(), 6)
    }

    func testABookIsNeverReplaced() throws {
        _ = try newBook()
        XCTAssertThrowsError(try newBook(title: "Anders"))
        XCTAssertEqual(try MobileBook(url: folder.appendingPathComponent("Sommer.crea")).title, "Ein Sommer am See")
    }

    func testConnectSendsTheWholeHistory() throws {
        let book = try newBook()
        try write(book, "Es war der erste warme Tag.\n")
        _ = try book.saveVersion(author: author)
        try write(book, "Es war der erste warme Tag. Noch nicht gesichert.\n")
        let server = try server()

        try book.connect(to: server.path, author: author, credentials: GitCredentials(), hostKeys: nil)
        XCTAssertEqual(book.server, server.path)
        XCTAssertEqual(try book.repository.changedPaths(), [], "what wasn't saved went along")
        XCTAssertEqual(try GitRepository.open(server).resolve("refs/heads/main")?.hex, book.repository.headCommit)
        XCTAssertEqual(try book.repository.unsentWork().versions, 0)
        XCTAssertEqual(try book.repository.log().count, 3)

        // From now on it syncs like a book that came from the server.
        let result = try book.sync(author: author, credentials: GitCredentials(), hostKeys: nil)
        guard case .upToDate = result.integration else { return XCTFail("\(result.integration)") }
        XCTAssertFalse(result.pushed)
        try write(book, "Es war der erste warme Tag. Später.\n")
        XCTAssertTrue(try book.sync(author: author, credentials: GitCredentials(), hostKeys: nil).pushed)
        XCTAssertEqual(try GitRepository.open(server).resolve("refs/heads/main")?.hex, book.repository.headCommit)
    }

    func testAServerWithAnotherBookIsRefused() throws {
        let server = try server()
        try newBook("Erstes", title: "Erstes").connect(to: server.path, credentials: GitCredentials(), hostKeys: nil)
        let other = try GitRepository.open(server).resolve("refs/heads/main")?.hex

        let book = try newBook("Zweites", title: "Zweites")
        let head = book.repository.headCommit
        XCTAssertThrowsError(try book.connect(to: server.path, credentials: GitCredentials(), hostKeys: nil)) { error in
            XCTAssertEqual(error as? ConnectError, .notEmpty)
        }
        XCTAssertNil(book.server, "still only on this device")
        XCTAssertEqual(book.repository.references(matching: "refs/remotes/*"), [])
        XCTAssertEqual(book.repository.headCommit, head)
        XCTAssertEqual(try GitRepository.open(server).resolve("refs/heads/main")?.hex, other, "the server's book is untouched")
    }

    func testAServerThatCantBeReachedChangesNothing() throws {
        let book = try newBook()
        XCTAssertThrowsError(try book.connect(to: folder.appendingPathComponent("fehlt.git").path, credentials: GitCredentials(), hostKeys: nil))
        XCTAssertNil(book.server)
        let server = try server()
        try book.connect(to: server.path, credentials: GitCredentials(), hostKeys: nil)
        XCTAssertThrowsError(try book.connect(to: server.path, credentials: GitCredentials(), hostKeys: nil)) { error in
            XCTAssertEqual(error as? ConnectError, .hasServer)
        }
    }

    func testFolderNames() {
        XCTAssertEqual(AppModel.folderName(for: "Ein Sommer am See"), "Ein Sommer am See")
        XCTAssertEqual(AppModel.folderName(for: "Teil 1/2: Anfang"), "Teil 1-2- Anfang")
        XCTAssertEqual(AppModel.folderName(for: ".versteckt"), "versteckt")
        XCTAssertEqual(AppModel.folderName(for: "  "), "Neues Buch")
    }
}
