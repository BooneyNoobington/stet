import XCTest
@testable import ZadurMobile
import ZadurKit

/// Snapshots (Crea spec §9.6) as the Mac makes them, and a scene's history with them.
final class SnapshotTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private let device = "test01"
    private var folder: URL!
    private var book: MobileBook!
    private var sceneID: String!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("schnapp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Ein Sommer am See", author: author)
        sceneID = try XCTUnwrap(book.manifest.sceneIDs.first)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String) throws {
        var scene = try book.readScene(sceneID)
        scene.body = text
        try book.writeScene(scene)
    }

    @discardableResult private func snapshot() async throws -> String? {
        try await MobileBook.snapshot(of: book.url, device: device, author: author)
    }

    private var ref: String { Snapshots.ref(device: device) }
    private var indexFile: URL { book.url.appendingPathComponent(".git/index") }

    func testASnapshotChangesNothingElse() async throws {
        try write("Es war der erste warme Tag.\n")
        let head = book.repository.headCommit
        let index = try Data(contentsOf: indexFile)

        let commitMade = try await snapshot()
        let commit = try XCTUnwrap(commitMade)
        XCTAssertEqual(book.repository.resolve(ref)?.hex, commit)
        XCTAssertEqual(book.repository.headCommit, head, "no branch moves")
        XCTAssertEqual(try Data(contentsOf: indexFile), index, "the index stays as it was")
        XCTAssertEqual(try book.repository.changedPaths(), ["\(MobileBook.scenesFolder)/\(sceneID!).md"], "the text is still unsaved")
        XCTAssertEqual(try book.readScene(sceneID).body, "Es war der erste warme Tag.\n")

        let made = try await MobileBook.history(ofScene: sceneID, in: book.url, device: device)[0]
        XCTAssertTrue(made.isSnapshot)
        XCTAssertEqual(book.repository.message(of: commit), "Schnappschuss\n\nCrea-Snapshot: test01\n")
        XCTAssertEqual(made.commit.trailers["Snapshot"], "test01")
        XCTAssertEqual(made.commit.email, "lene@example.com")
        XCTAssertEqual(made.text, "Es war der erste warme Tag.\n")
        XCTAssertEqual(book.repository.find("\(commit)^")?.hex, head, "after the last version")
    }

    func testNothingNewNoSnapshot() async throws {
        let none = try await snapshot()
        XCTAssertNil(none, "the same as the last version")
        try write("Eins.\n")
        let first = try await snapshot()
        XCTAssertNotNil(first)
        let again = try await snapshot()
        XCTAssertNil(again, "the same as the last snapshot")
    }

    func testSnapshotsFollowEachOtherUntilAVersion() async throws {
        try write("Eins.\n")
        let firstMade = try await snapshot()
        let first = try XCTUnwrap(firstMade)
        try write("Eins. Zwei.\n")
        let secondMade = try await snapshot()
        let second = try XCTUnwrap(secondMade)
        XCTAssertEqual(book.repository.find("\(second)^")?.hex, first)

        _ = try book.saveVersion(author: author)
        try write("Eins. Zwei. Drei.\n")
        let thirdMade = try await snapshot()
        let third = try XCTUnwrap(thirdMade)
        XCTAssertEqual(book.repository.find("\(third)^")?.hex, book.repository.headCommit, "starts again from the new version")
    }

    func testAScenesHistory() async throws {
        try write("Eins.\n")
        _ = try book.saveVersion(author: author)
        // A version that doesn't touch this scene isn't in its history.
        _ = try book.addScene(toChapter: try XCTUnwrap(book.manifest.chapters.first?.id), after: sceneID)
        _ = try book.saveVersion(author: author)
        try write("Eins. Zwei.\n")
        try await snapshot()
        try write("Eins. Zwei. Drei.\n")
        try await snapshot()

        let history = try await MobileBook.history(ofScene: sceneID, in: book.url, device: device)
        XCTAssertEqual(history.map(\.text), ["Eins. Zwei. Drei.\n", "Eins. Zwei.\n", "Eins.\n", ""])
        XCTAssertEqual(history.map(\.isSnapshot), [true, true, false, false])
        // Another device's snapshots aren't listed.
        let elsewhere = try await MobileBook.history(ofScene: sceneID, in: book.url, device: "anderes")
        XCTAssertEqual(elsewhere.count, 2)
    }

    func testSnapshotsGoAlongToTheServer() async throws {
        let server = folder.appendingPathComponent("server.git")
        _ = try GitRepository.create(at: server, bare: true)
        try write("Eins.\n")
        let commitMade = try await snapshot()
        let commit = try XCTUnwrap(commitMade)
        // Connecting saves a version first, then sends: the snapshot goes along.
        try book.connect(to: server.path, author: author, credentials: GitCredentials(), device: device)
        XCTAssertEqual(try GitRepository.open(server).resolve(ref)?.hex, commit)
    }
}
