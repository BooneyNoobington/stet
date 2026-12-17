import XCTest
@testable import ZadurMobile
import ZadurKit

/// The writing statistics as the Mac reads them (`BookVersions.writingStats`), with libgit2.
final class StatsTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!
    private var book: MobileBook!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("statistik-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Ein Sommer am See", author: author)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String) throws {
        var scene = try book.readScene(try XCTUnwrap(book.manifest.sceneIDs.first))
        scene.body = text
        try book.writeScene(scene)
    }

    func testDaysProgressAndExperiments() async throws {
        try write("Eins zwei drei.\n")
        _ = try book.saveVersion(author: author, activeMinutes: 12)
        try write("Eins zwei drei vier fünf.\n")
        _ = try book.saveVersion(author: author, activeMinutes: 3)
        // An experiment, named as the Mac names them, with a version of its own.
        let repository = book.repository
        try write("Eins zwei drei vier fünf sechs sieben acht.\n")
        let tree = try repository.workingTree()
        let head = try XCTUnwrap(repository.resolve("HEAD"))
        let side = try repository.commit(
            tree: tree, parents: [head],
            message: "Versuch\n\nCrea-Words: 8\nCrea-Words-Delta: +3\nCrea-Active-Minutes: 5\n", author: author
        )
        try repository.setReference("refs/heads/experiments/versuch", to: side)
        try write("Eins zwei drei vier fünf.\n")

        let stats = try await MobileBook.versions(of: book.url).writingStats(wordCountsFile: nil)
        let today = try XCTUnwrap(stats.day(Date()))
        XCTAssertEqual(today.versions, 4, "the new book, two versions, the experiment's")
        XCTAssertEqual(today.minutes, 20)
        XCTAssertEqual(today.words, 8)
        XCTAssertEqual(stats.progress.map(\.words), [0, 3, 5], "only the open version's line")
        XCTAssertEqual(stats.streak(), 1)
    }

    func testVersionsWithoutCountsAreCountedFromTheirFiles() async throws {
        try write("Der Wind kam von Westen.\n")
        // A version made with another program: no Crea- trailers.
        _ = try book.repository.commitAll(message: "Von Hand\n", author: author)
        let file = folder.appendingPathComponent("zahlen.json")

        let stats = try await MobileBook.versions(of: book.url).writingStats(wordCountsFile: file)
        XCTAssertEqual(stats.progress.map(\.words), [0, 5])
        XCTAssertEqual(stats.day(Date())?.words, 5)
        let remembered = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))
        XCTAssertEqual(remembered[try XCTUnwrap(book.repository.headCommit)], 5, "counted once, then remembered")
    }

    func testTheTimelineReadsTheScenesFacts() throws {
        var scene = try book.readScene(try XCTUnwrap(book.manifest.sceneIDs.first))
        scene.factList = [Fact("Datum", "14.7.1998"), Fact("Ort", "Am See")]
        try book.writeScene(scene)
        let entry = try XCTUnwrap(book.manifest.timeline { try? self.book.readScene($0) }.first)
        XCTAssertEqual(entry.time, StoryTime(year: 1998, month: 7, day: 14))
        XCTAssertEqual(entry.place, "Am See")
        XCTAssertFalse(entry.isFlashback)
    }
}
