import XCTest
@testable import ZadurMobile
import ZadurKit

/// Comments and TODOs on the phone: the Mac's CriticMarkup code, and whose comments they are.
@MainActor
final class CommentTests: XCTestCase {
    func testWhoseBookItIs() {
        XCTAssertNil(CriticMarkup.commentAuthor(writer: "Paul Weber", bookAuthors: ["Paul Weber"]))
        XCTAssertNil(CriticMarkup.commentAuthor(writer: "paul", bookAuthors: ["Paul Weber"]), "a first name is enough")
        XCTAssertNil(CriticMarkup.commentAuthor(writer: "Jurgen Weiß", bookAuthors: ["Jürgen Weiß"]))
        XCTAssertNil(CriticMarkup.commentAuthor(writer: "Gisela", bookAuthors: []), "a book without authors is one's own")
        XCTAssertNil(CriticMarkup.commentAuthor(writer: " ", bookAuthors: ["Paul Weber"]))
        XCTAssertEqual(CriticMarkup.commentAuthor(writer: "Gisela", bookAuthors: ["Paul Weber"]), "Gisela")
        XCTAssertEqual(CriticMarkup.commentAuthor(writer: "Pau", bookAuthors: ["Paul Weber"]), "Pau")
        XCTAssertNil(CriticMarkup.commentAuthor(writer: "Gisela", bookAuthors: ["Paul Weber", "Gisela Brandt"]), "co-authors")
    }

    /// "My book" (a pen name) stays on this device: the mark is in `.local/`, which git ignores.
    func testMarkingABookAsOnesOwn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("own-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let author = try XCTUnwrap(Author(name: "Lene Test", email: "lene@example.com"))
        let book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Sommer", author: author)
        try CriticMarkup.OwnBookMark.set(true, in: book.url)
        XCTAssertTrue(CriticMarkup.OwnBookMark.isSet(in: book.url))
        XCTAssertEqual(try book.repository.changedPaths(), [], "never part of a version")
        try CriticMarkup.OwnBookMark.set(false, in: book.url)
        XCTAssertFalse(CriticMarkup.OwnBookMark.isSet(in: book.url))
    }

    func testSettlingAComment() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("comments-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let author = try XCTUnwrap(Author(name: "Lene Test", email: "lene@example.com"))
        let book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Sommer", author: author)
        var scene = try book.readScene(XCTUnwrap(book.manifest.sceneIDs.first))
        scene.body = "Der Bus {==hielt==}{>>@Gisela: Zu knapp?<<} am See.{>>TODO: Uhrzeit<<}\n"
        try book.writeScene(scene)

        let notes = CriticMarkup.notes(in: try book.readScene(scene.id).body, sceneID: scene.id, sceneTitle: "")
        XCTAssertEqual(notes.map(\.kind), [.comment, .todo])
        XCTAssertEqual(notes.first?.author, "Gisela")
        XCTAssertEqual(notes.first?.highlighted, "hielt")

        scene.body = try XCTUnwrap(CriticMarkup.removing(notes[0], from: scene.body))
        XCTAssertEqual(scene.body, "Der Bus hielt am See.{>>TODO: Uhrzeit<<}\n", "the passage stays as text")
        XCTAssertNil(CriticMarkup.removing(notes[1], from: scene.body), "offsets from before the change: refused")
    }
}
