import XCTest
@testable import ZadurMobile
import ZadurKit

/// The wiki on the phone: the Mac's own code (WikiModel.swift), so its files are the Mac's.
final class WikiTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!
    private var book: MobileBook!
    private var wiki: WikiFolder { WikiFolder(book: book.url) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wiki-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Ein Sommer am See", author: author)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String) throws {
        var scene = try book.readScene(XCTUnwrap(book.manifest.sceneIDs.first))
        scene.body = text
        try book.writeScene(scene)
    }

    func testEntriesAreTheMacsFiles() throws {
        var mara = try wiki.create(title: "Mara Kessler", kind: .character)
        mara.aliases = ["Mara", "die Kapitänin"]
        mara.facts = [Fact("Geboren", "1921"), Fact("Herkunft", "[[Hamburg]]")]
        mara.body = "Fährt den Kutter.\n"
        try wiki.save(mara)
        try wiki.create(title: "Recherche Hafen", kind: .note)
        try wiki.create(title: "Hamburg", kind: .place)

        XCTAssertEqual(try String(contentsOf: book.url.appendingPathComponent("wiki/Mara-Kessler.md"), encoding: .utf8), """
            ---
            title: "Mara Kessler"
            kind: character
            aliases:
            - "Mara"
            - "die Kapitänin"
            facts:
              "Geboren": "1921"
              "Herkunft": "[[Hamburg]]"
            ---
            Fährt den Kutter.

            """)
        XCTAssertEqual(wiki.entries().map(\.title), ["Mara Kessler", "Hamburg", "Recherche Hafen"], "by kind, then title")
        XCTAssertEqual(wiki.entry(named: "die Kapitänin")?.id, "Mara-Kessler")
        XCTAssertEqual(try wiki.create(title: "mara kessler", kind: .character).id, "mara-kessler-2", "file names ignore case")

        try wiki.delete(mara)
        XCTAssertNil(wiki.entry(named: "Mara"))
    }

    func testAVersionSaysWiki() throws {
        try wiki.create(title: "Recherche Hafen", kind: .note)
        XCTAssertEqual(try book.saveVersion(author: author)?.subject, "Wiki")
    }

    func testWhereANameOccurs() throws {
        var mara = try wiki.create(title: "Mara", kind: .character)
        try write("Der Bus hielt. Maras Koffer stand am Steg, und Mara sah zum Haus.{>>Mara?<<}\n")
        let scene = try XCTUnwrap(book.manifest.sceneIDs.first)
        let mentions = wiki.appearances(of: mara, in: book.manifest.sceneIDs) { try? self.book.readScene($0).body }
        XCTAssertEqual(mentions.map(\.sceneID), [scene])
        XCTAssertEqual(mentions.map(\.count), [2], "with genitive s, without the comment")
        XCTAssertEqual(wiki.firstMention(of: mara, in: try book.readScene(scene).body), NSRange(location: 15, length: 5))

        mara.notMeant = ["Maras"]
        XCTAssertEqual(wiki.appearances(of: mara, in: book.manifest.sceneIDs) { try? self.book.readScene($0).body }.map(\.count), [1])
    }
}
