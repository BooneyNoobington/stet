import XCTest
@testable import ZadurMobile
import ZadurKit

/// The book's own details and its pages outside the story (dedication, foreword, afterword …) on
/// the iPad, with the Mac's rules (shared: `Manifest`, `BookLicense`, `PageKind`).
final class BookDetailsTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!
    private var book: MobileBook!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("buch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Sommer", author: author)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var first: String { book.manifest.sceneIDs[0] }

    func testOnlyWhatChangedIsWritten() throws {
        let original = BookDetails(book.manifest)
        XCTAssertEqual(original.title, "Sommer")
        XCTAssertEqual(original.authors, "Lene Test")
        XCTAssertEqual(original.quotes, .guillemets)
        XCTAssertNil(original.license)

        var draft = original
        draft.title = " Ein Sommer am See "
        draft.authors = "Lene Test, Paul Beispiel,"
        draft.license = "CC-BY-SA-4.0"
        draft.rights = "© 2026 Lene Test\nUmschlag: Paul Beispiel"
        draft.factFields = "Datum, Ort, Wetter"
        // A sync brought a new language meanwhile: it stays, as the sheet didn't touch it.
        try book.updateManifest { $0.language = "de-AT" }
        try book.updateManifest { draft.apply(to: &$0, since: original) }

        let manifest = try MobileBook(url: book.url).manifest
        XCTAssertEqual(manifest.title, "Ein Sommer am See")
        XCTAssertEqual(manifest.authors, ["Lene Test", "Paul Beispiel"])
        XCTAssertEqual(manifest.license, "CC-BY-SA-4.0")
        XCTAssertEqual(manifest.rightsStatement(fallbackYear: 2030), "© 2026 Lene Test\nUmschlag: Paul Beispiel")
        XCTAssertEqual(manifest.sceneFactFields, ["Datum", "Ort", "Wetter"])
        XCTAssertEqual(manifest.language, "de-AT")
        XCTAssertNil(manifest.quotes, "not chosen: they go on following the language")

        // Emptied: the rights are nobody's words again, the licence all rights reserved; the
        // title stays, since the shelf needs one.
        let written = BookDetails(manifest)
        draft = written
        draft.title = "  "
        draft.rights = " \n"
        draft.license = nil
        try book.updateManifest { draft.apply(to: &$0, since: written) }
        XCTAssertEqual(book.manifest.title, "Ein Sommer am See")
        XCTAssertNil(book.manifest.rights)
        XCTAssertNil(book.manifest.license)
        XCTAssertEqual(book.manifest.rightsStatement(fallbackYear: 2030), "© \(try XCTUnwrap(book.manifest.year)) Lene Test, Paul Beispiel")
    }

    func testLanguagesHaveGermanNames() {
        XCTAssertEqual(BookDetails.name(ofLanguage: "de"), "Deutsch")
        XCTAssertEqual(BookDetails.name(ofLanguage: "en"), "Englisch")
        XCTAssertFalse(BookDetails.name(ofLanguage: "xx-unbekannt").isEmpty)
    }

    func testPagesAsOnTheMac() throws {
        let afterword = try book.addPage(.afterword), dedication = try book.addPage(.dedication)
        XCTAssertEqual(book.textOrder, [dedication.id, first, afterword.id])
        XCTAssertEqual(try book.readScene(dedication.id).title, "Widmung")
        XCTAssertEqual(book.unplacedSceneIDs(), [])
        XCTAssertEqual(book.totalWords(), 0)
        var page = try book.readScene(dedication.id)
        page.body = "Für Lene und Paul.\n"
        try book.writeScene(page)
        XCTAssertEqual(book.totalWords(), 0, "pages aren't the story")

        // Its details: the kind, a title and a status; no chapter, no facts.
        let original = try XCTUnwrap(book.details(scene: dedication.id, chapter: nil))
        XCTAssertEqual(original.pageKind, .dedication)
        XCTAssertNil(original.chapterID)
        var draft = original
        draft.pageKind = .epigraph
        draft.sceneTitle = "Motto"
        try book.applyDetails(draft, since: original)
        XCTAssertEqual(book.manifest.page(dedication.id)?.pageKind, .epigraph)
        XCTAssertEqual(try book.readScene(dedication.id).title, "Motto")
        XCTAssertEqual(try book.readScene(dedication.id).body, "Für Lene und Paul.\n")

        XCTAssertTrue(book.hasText(dedication.id))
        try book.deleteScene(dedication.id)
        XCTAssertFalse(book.hasText(dedication.id))
        XCTAssertEqual(try MobileBook(url: book.url).manifest.front, [])
        XCTAssertNil(book.details(scene: dedication.id, chapter: nil))
        XCTAssertNil(book.details(scene: nil, chapter: nil))
    }

    /// A scene file the book doesn't mention shows up, and goes into a chapter from there.
    func testAnUnplacedSceneCanBePlaced() throws {
        try Data("Verloren.\n".utf8).write(to: book.sceneURL("verl0r"))
        XCTAssertEqual(book.textOrder, [first, "verl0r"])
        XCTAssertNotNil(book.details(scene: "verl0r", chapter: nil))
        try book.updateManifest { $0.moveScene("verl0r", toChapter: book.manifest.chapters[0].id, at: .max) }
        XCTAssertEqual(book.manifest.sceneIDs, [first, "verl0r"])
        XCTAssertEqual(book.unplacedSceneIDs(), [])
    }

    /// Changing the text in the editor touches only what differs, so the cursor stays.
    func testTheEditorChangesOnlyWhatDiffers() async throws {
        func apply(_ old: String, _ new: String) -> String {
            guard let (range, replacement) = WebEditor.difference(from: old, to: new) else { return old }
            return (old as NSString).replacingCharacters(in: range, with: replacement)
        }
        for (old, new) in [("\"Ja\", sagte sie.", "»Ja«, sagte sie."), ("", "Neu"), ("Alt", ""), ("aa", "aaa"), ("abcabc", "abc"),
                           ("So 🌧️ war es", "So 🌦️ war es"), ("😀😁", "😀😂"), ("😀", "😁😀")] {
            XCTAssertEqual(apply(old, new), new)
        }
        XCTAssertNil(WebEditor.difference(from: "Gleich", to: "Gleich"))
        let range = try XCTUnwrap(WebEditor.difference(from: "Der Bus hielt am Steg.", to: "Der Zug hielt am Steg.")?.range)
        XCTAssertEqual(range, NSRange(location: 4, length: 3))
    }
}
