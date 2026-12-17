import XCTest
@testable import ZadurMobile
import ZadurKit

/// Scenes and chapters added, moved, renamed and deleted on the phone, with the Mac's rules
/// (shared: `Manifest.insertScene`, `newChapterTitle`, `moveScene`, `removeChapter` …).
final class StructureTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!
    private var book: MobileBook!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("struktur-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Sommer", author: author)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var first: String { book.manifest.sceneIDs[0] }
    private var chapter1: String { book.manifest.chapters[0].id }

    private func write(_ id: String, title: String? = nil, _ text: String) throws {
        var scene = try book.readScene(id)
        scene.title = title
        scene.body = text
        try book.writeScene(scene)
    }

    func testANewSceneGoesRightAfterTheOneItFollows() throws {
        let first = first
        let later = try book.addScene(toChapter: chapter1, after: first).id
        let between = try book.addScene(toChapter: chapter1, after: first).id
        let last = try book.addScene(toChapter: chapter1).id
        XCTAssertEqual(book.manifest.sceneIDs, [first, between, later, last])
        XCTAssertEqual(Set(book.manifest.sceneIDs).count, 4)
        XCTAssertEqual(try Data(contentsOf: book.sceneURL(between)), Data())
        // Written to disk: the book opened again has them.
        XCTAssertEqual(try MobileBook(url: book.url).manifest, book.manifest)
        XCTAssertEqual(try book.saveVersion(author: author)?.subject,
                       "Neu: „Leere Szene“, „Leere Szene“, „Leere Szene“ · Struktur geändert")
    }

    func testANewChapterIsNamedAsOnTheMac() throws {
        let second = try book.addChapter(title: book.manifest.newChapterTitle, after: chapter1)
        let between = try book.addChapter(title: book.manifest.newChapterTitle, after: chapter1)
        XCTAssertEqual(book.manifest.chapters.map(\.title), ["Kapitel 1", "Kapitel 3", "Kapitel 2"])
        XCTAssertEqual(book.manifest.chapters.map(\.id), [chapter1, between.id, second.id])
        XCTAssertEqual(second.sceneIDs.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: book.sceneURL(second.sceneIDs[0]).path))
        XCTAssertTrue(second.id.hasPrefix("c"))
    }

    func testDeletingASceneKeepsItInTheHistory() throws {
        try write(first, title: "Am Steg", "Das Wasser war kalt.\n")
        _ = try book.saveVersion(author: author)
        let unsaved = try book.addScene(toChapter: chapter1).id
        XCTAssertTrue(book.isSaved(scene: first))
        XCTAssertFalse(book.isSaved(scene: unsaved))

        let gone = first
        try book.deleteScene(gone)
        XCTAssertEqual(book.manifest.sceneIDs, [unsaved])
        XCTAssertFalse(FileManager.default.fileExists(atPath: book.sceneURL(gone).path))
        XCTAssertEqual(try book.saveVersion(author: author)?.subject,
                       "Neu: „Leere Szene“ · Entfernt: „Am Steg“ · Struktur geändert · -4 Wörter")
        XCTAssertNotNil(book.repository.contents(of: "scenes/\(gone).md", at: "HEAD~1"))
    }

    func testMovingAndDissolving() throws {
        let a = first
        let b = try book.addScene(toChapter: chapter1).id
        let chapter2 = try book.addChapter(title: "Zwei", after: chapter1)
        let c = chapter2.sceneIDs[0]

        try book.updateManifest { $0.moveScene(a, toChapter: chapter2.id, at: .max) }
        XCTAssertEqual(book.manifest.chapters.map(\.sceneIDs), [[b], [c, a]])

        try book.updateManifest { $0.moveStructureNode(containingChapter: chapter2.id, by: -1) }
        XCTAssertEqual(book.manifest.chapters.map(\.title), ["Zwei", "Kapitel 1"])

        // Dissolving the first chapter: its scenes go to the next one, at the end.
        try book.updateManifest { $0.removeChapter(chapter2.id) }
        XCTAssertEqual(book.manifest.chapters.map(\.sceneIDs), [[b, c, a]])
        XCTAssertEqual(try MobileBook(url: book.url).manifest, book.manifest)
    }

    func testRenaming() throws {
        try write(first, "Das Wasser war kalt.\n")
        var scene = try book.readScene(first)
        XCTAssertEqual(scene.displayTitle, TextStats.opening(of: "Das Wasser war kalt.\n"))
        scene.title = "Am Steg"
        try book.writeScene(scene)
        XCTAssertEqual(try book.readScene(first).displayTitle, "Am Steg")
        XCTAssertEqual(try book.readScene(first).body, "Das Wasser war kalt.\n")
        scene.title = ""
        try book.writeScene(scene)
        XCTAssertNil(try book.readScene(first).title)

        try book.updateManifest { $0.updateChapter(chapter1) { $0.title = "Der Anfang" } }
        XCTAssertEqual(try MobileBook(url: book.url).manifest.chapters.map(\.title), ["Der Anfang"])
    }

    func testNothingChangedWritesNothing() throws {
        let target = book.url.appendingPathComponent(Manifest.fileName)
        let before = try FileManager.default.attributesOfItem(atPath: target.path)[.modificationDate] as? Date
        try book.updateManifest { $0.moveStructureNode(containingChapter: chapter1, by: -1) }  // nowhere to go
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: target.path)[.modificationDate] as? Date, before)
        XCTAssertEqual(try book.repository.changedPaths(), [])
    }
}
