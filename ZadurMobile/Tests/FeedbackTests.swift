import XCTest
@testable import ZadurMobile
import ZadurKit

/// The feedback inbox on the device, through the app's model and its editor. How Word files are
/// read and passages found, ZadurCore's WordDocumentTests and FeedbackTests check.
@MainActor
final class FeedbackTests: XCTestCase {
    private var folder: URL!
    private var model: AppModel!
    private var automaticBackups = false
    private let author = Author(name: "Lene Test", email: "lene@example.com")!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = AppModel()
        // Saving a version also makes the day's backup, in the app's own folder: not from here.
        automaticBackups = model.backupSettings.automatic
        model.backupSettings.automatic = false
    }

    override func tearDown() async throws {
        if model.bookTitle != nil { await model.closeBook() }
        model.backupSettings.automatic = automaticBackups
        model = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// A saved book of two scenes and a foreword, opened with the first scene in the editor.
    private func openBook() async throws -> (first: String, second: String, page: String) {
        let book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Sommer", author: author)
        func write(_ text: String, _ id: String) throws {
            var scene = try book.readScene(id)
            scene.body = text
            try book.writeScene(scene)
        }
        let first = book.manifest.sceneIDs[0]
        let second = try book.addScene(toChapter: book.manifest.chapters[0].id, after: first).id
        let page = try book.addPage(.foreword).id
        try write("Lene kam an. Der Bus hielt am See.\n", first)
        try write("Der Bus fuhr weiter. Dann war es still.\n\nAm Abend klopfte es.\n\nNiemand *war* da. Ende.\n", second)
        try write("Ein Wort {>>Noch eins?<<} vorab.\n", page)
        _ = try book.saveVersion(author: author)
        await model.openBook(book.url)
        XCTAssertEqual(model.bookTitle, "Sommer", model.status)
        model.selectedSceneID = first
        await model.openInEditor(first)
        return (first, second, page)
    }

    private func body(_ id: String) throws -> String { try XCTUnwrap(model.scene(id)).body }

    private var wordFile: URL { get throws { try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Rueckgabe", withExtension: "docx")) } }

    func testAReturnedWordFile() async throws {
        let (first, second, _) = try await openBook()
        let comments = try await model.wordComments(in: wordFile)
        XCTAssertEqual(comments.map(\.author), ["Gisela", "Horst", "Gisela", "Gisela"])
        let entry = try XCTUnwrap(model.addFeedback(from: " Gisela ", received: Date(), refersTo: nil, text: "", attachments: [wordFile], wordComments: comments))
        XCTAssertEqual(entry.from, "Gisela")
        XCTAssertEqual(model.openFeedbackCount, 1)
        XCTAssertNotNil(model.attachment(entry.attachments[0]))

        // Into the open scene: in the editor, as an edit, and on disk.
        var missing = await model.place([0], of: entry)
        XCTAssertEqual(missing, [])
        XCTAssertEqual(try body(first), "Lene kam an. Der {==Bus==}{>>@Gisela: Nur das Wort Zweiter Absatz<<} hielt am See.\n")
        let shown = try await model.editor.text()
        XCTAssertEqual(shown, try body(first))
        XCTAssertEqual(model.feedback.first?.wordComments.map(\.placed), [true, false, false, false])

        // The rest, into a scene that isn't open; the last one's passage isn't in this book.
        missing = await model.place([1, 2, 3], of: try XCTUnwrap(model.feedback.first))
        XCTAssertEqual(missing, [3])
        XCTAssertEqual(try body(second), "{==Der Bus fuhr weiter.==}{>>@Horst: Ohne Markierung<<} Dann war es still.\n\nAm {==Abend klopfte es.==}{>>@Gisela: Zwei Absätze<<}\n\nNiemand *war* da. Ende.\n")
        XCTAssertEqual(model.status, "2 Kommentare stehen im Text. Eine Stelle gibt es so nicht mehr.")
        XCTAssertEqual(model.feedback.first?.openComments.map(\.text), ["Mit Änderungen"])
        XCTAssertEqual(model.editorSceneID, first, "many at once leave the open scene open")

        // That one at the cursor, with the passage it was about.
        await model.editor.select(from: 4, to: 4)
        await model.placeAtCursor(3, of: try XCTUnwrap(model.feedback.first))
        let atCursor = try body(first)
        XCTAssertTrue(atCursor.hasPrefix("Lene{>>@Gisela: „Tür stand offen“: Mit Änderungen<<} kam an."), atCursor)
        XCTAssertEqual(model.feedback.first?.openComments, [])

        // The comments' list has them all, the foreword's too, and the next version says "Feedback".
        await model.loadNotes()
        XCTAssertEqual(model.notes.compactMap(\.author).sorted(), ["Gisela", "Gisela", "Gisela", "Horst"])
        XCTAssertTrue(model.notes.contains { $0.text == "Noch eins?" })
        await model.saveVersion()
        XCTAssertTrue(model.versions.first?.subject.contains("Feedback") == true, model.status)
        XCTAssertTrue(model.isSaved(feedback: entry))
    }

    /// A remark from the feedback's text goes around what's selected in the scene, and on top of
    /// a comment that's already there beside it.
    func testARemarkBecomesAComment() async throws {
        let (first, _, _) = try await openBook()
        await model.editor.select(from: 17, to: 20)
        let inserted = await model.insertComment(" Welcher\nBus? ", from: "Gisela")
        XCTAssertTrue(inserted)
        XCTAssertEqual(try body(first), "Lene kam an. Der {==Bus==}{>>@Gisela: Welcher Bus?<<} hielt am See.\n")
        await model.editor.select(from: 20, to: 23)
        await model.insertComment("Der rote", from: "")
        XCTAssertEqual(try body(first), "Lene kam an. Der {==Bus==}{>>@Gisela: Welcher Bus?<<}{>>Der rote<<} hielt am See.\n")
        let empty = await model.insertComment("  ", from: "Gisela")
        XCTAssertFalse(empty)
        model.selectedSceneID = nil
        let nowhere = await model.insertComment("Wohin?", from: "Gisela")
        XCTAssertFalse(nowhere, "no scene is open")
    }

    func testEntries() async throws {
        _ = try await openBook()
        let photo = try LentFile.place(for: "Foto 1.jpg")
        try Data("Bild".utf8).write(to: photo)
        let entry = try XCTUnwrap(model.addFeedback(from: "Horst", received: Date(), refersTo: nil, text: "Schön!", attachments: [photo]))
        LentFile.remove(photo)
        XCTAssertEqual(FeedbackFolder.displayName(ofAttachment: entry.attachments[0], in: entry), "Foto 1.jpg")
        let copy = try XCTUnwrap(model.attachment(entry.attachments[0]))
        XCTAssertFalse(model.isSaved(feedback: entry))
        model.setDone(true, entry)
        XCTAssertEqual(model.openFeedbackCount, 0)
        XCTAssertEqual(model.feedbackNames, ["Horst"])
        model.feedbackPath = [entry.id]
        model.deleteFeedback(entry)
        XCTAssertEqual(model.feedback, [])
        XCTAssertEqual(model.feedbackPath, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        await model.closeBook()
        XCTAssertFalse(model.showsFeedback)
    }

    /// What changed in the open scene since the version that was read.
    func testComparingWithTheVersionRead() async throws {
        let (first, _, _) = try await openBook()
        await model.setMilestone(name: "An Gisela", note: "")
        let tag = try XCTUnwrap(model.milestones.first?.tag)
        let changed = try await model.replaceInEditor(first, with: "Lene kam spät an. Der Bus hielt am See.\n")
        XCTAssertTrue(changed)
        let entry = try XCTUnwrap(model.addFeedback(from: "Gisela", received: Date(), refersTo: tag, text: "Gut.", attachments: []))
        let version = await model.versionRead(for: entry)
        XCTAssertEqual(version?.text, "Lene kam an. Der Bus hielt am See.\n")
        XCTAssertEqual(model.sceneHistory?.current, "Lene kam spät an. Der Bus hielt am See.\n")
        XCTAssertTrue(model.milestoneLabel(tag).hasPrefix("An Gisela ("))

        // And that version can be brought back.
        let restored = await model.restore(try XCTUnwrap(version))
        XCTAssertTrue(restored, model.status)
        XCTAssertEqual(try body(first), "Lene kam an. Der Bus hielt am See.\n")

        model.addScene(after: first)
        let added = try XCTUnwrap(model.selectedSceneID)
        await model.openInEditor(added)
        let none = await model.versionRead(for: entry)
        XCTAssertNotEqual(added, first)
        XCTAssertNil(none, "the scene wasn't there yet")
        XCTAssertTrue(model.isProblem)
        // A mark that's gone, or isn't one.
        var lost = entry
        lost.refersTo = "--all"
        let nothing = await model.versionRead(for: lost)
        XCTAssertNil(nothing)
    }
}
