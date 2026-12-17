import XCTest
@testable import ZadurMobile
import ZadurKit

/// A scene's and a chapter's details (the Mac's Inspector ▸ Details) on the phone, written with
/// the Mac's rules (shared: `Manifest.setFact`, `Fact.setting`, `effectiveFacts`).
final class DetailsTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!
    private var book: MobileBook!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("details-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Sommer", author: author)
        var scene = try book.readScene(first)
        scene.body = "Es war der erste warme Tag.\n"
        try book.writeScene(scene)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var first: String { book.manifest.sceneIDs[0] }
    private var chapter1: String { book.manifest.chapters[0].id }

    private func details() throws -> Details {
        try XCTUnwrap(book.details(scene: first, chapter: chapter1))
    }

    func testDetailsAreWrittenAsTheMacWritesThem() throws {
        let original = try details()
        XCTAssertEqual(original.sceneTitle, "")
        XCTAssertTrue(original.opening.hasPrefix("Es war der erste"))
        XCTAssertEqual(original.sceneFacts.map(\.key), Manifest.defaultFactFields)
        XCTAssertEqual(original.chapterTitle, "Kapitel 1")
        XCTAssertNil(original.partID)

        var draft = original
        draft.sceneTitle = "Am Steg "
        draft.status = .revised
        draft.synopsis = "Lene kommt an."
        draft.sceneFacts[0].value = "14.3.1953"
        draft.chapterTitle = "Ankunft"
        draft.chapterFacts[2].value = "[[Hafen]]"
        try book.applyDetails(draft, since: original)

        // The scene file as the Mac's inspector writes it: the same calls on the same file.
        var expected = SceneFile.parse(id: first, text: "Es war der erste warme Tag.\n")
        expected.title = "Am Steg"
        expected.status = .revised
        expected.synopsis = "Lene kommt an."
        book.manifest.setFact("Datum", to: "14.3.1953", in: &expected)
        XCTAssertEqual(try String(contentsOf: book.sceneURL(first), encoding: .utf8), expected.serialized())
        XCTAssertEqual(try book.readScene(first).body, "Es war der erste warme Tag.\n", "the text stays as it was")

        let reopened = try MobileBook(url: book.url)
        XCTAssertEqual(reopened.manifest.chapters[0].title, "Ankunft")
        XCTAssertEqual(reopened.manifest.chapters[0].facts, [Fact("Ort", "[[Hafen]]")])
        let again = try XCTUnwrap(reopened.details(scene: first, chapter: chapter1))
        XCTAssertEqual(again.inherited("Ort", includingChapter: true), "Hafen", "the scene takes the chapter's place")
        XCTAssertEqual(reopened.manifest.inheritedFact("Ort", forScene: first), "Hafen", "as the Mac decides it")
        XCTAssertNotNil(try book.saveVersion(author: author))
    }

    func testOnlyWhatTheWriterChangedIsWritten() throws {
        let original = try details()
        // Meanwhile a sync brought another status and a chapter fact.
        var scene = try book.readScene(first)
        scene.status = .done
        try book.writeScene(scene)
        try book.updateManifest { $0.updateChapter(self.chapter1) { $0.facts = [Fact("Datum", "1953")] } }

        var draft = original
        draft.synopsis = "Neu."
        draft.chapterTitle = "  "  // never an empty title, as on the Mac
        try book.applyDetails(draft, since: original)
        let reread = try book.readScene(first)
        XCTAssertEqual(reread.synopsis, "Neu.")
        XCTAssertEqual(reread.status, .done, "the sync's status stays")
        XCTAssertEqual(book.manifest.chapters[0].facts, [Fact("Datum", "1953")])
        XCTAssertEqual(book.manifest.chapters[0].title, "Kapitel 1")

        // Nothing changed: nothing written, the front matter as it was byte for byte.
        let handWritten = "---\ntitle:   Am  See   # von Hand\nstatus: draft\n---\nText.\n"
        try handWritten.write(to: book.sceneURL(first), atomically: true, encoding: .utf8)
        _ = try book.saveVersion(author: author)
        let fresh = try details()
        try book.applyDetails(fresh, since: fresh)
        var renamedChapter = fresh
        renamedChapter.chapterTitle = "Ankunft"
        try book.applyDetails(renamedChapter, since: fresh)
        XCTAssertEqual(try String(contentsOf: book.sceneURL(first), encoding: .utf8), handWritten)
        XCTAssertEqual(try book.repository.changedPaths(), [Manifest.fileName])
    }

    func testAPartsFactsReachItsChapters() throws {
        try book.updateManifest { manifest in
            let chapter = manifest.chapters[0]
            manifest.structure = [.part(Part(id: "teil1", title: "Erster Teil", chapters: [chapter]))]
        }
        let original = try details()
        XCTAssertEqual(original.partID, "teil1")
        XCTAssertEqual(original.partTitle, "Erster Teil")
        var draft = original
        draft.partFacts[3].value = "Lene"  // Perspektive
        try book.applyDetails(draft, since: original)
        XCTAssertEqual(book.manifest.part(containingChapter: chapter1)?.facts, [Fact("Perspektive", "Lene")])
        let again = try details()
        XCTAssertEqual(again.inherited("Perspektive", includingChapter: true), "Lene")
        XCTAssertEqual(again.inherited("Perspektive", includingChapter: false), "Lene", "a chapter takes it too")
        XCTAssertEqual(book.manifest.effectiveFacts(ofScene: first, own: []), [Fact("Perspektive", "Lene")])
    }
}
