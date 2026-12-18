import XCTest
@testable import ZadurCore
@testable import ZadurKit

final class NotesTests: XCTestCase {
    func testNotesWithUTF16Offsets() {
        let body = "Grüße 🌊 vorab. {==Die Lichter==}{>>@Gisela: Zu früh?<<} Und {>>TODO: Tide prüfen<<} dann {>>Nur so<<}."
        let notes = CriticMarkup.notes(in: body, sceneID: "s", sceneTitle: "Szene")
        XCTAssertEqual(notes.map(\.kind), [.comment, .todo, .comment])
        XCTAssertEqual(notes[0].author, "Gisela")
        XCTAssertEqual(notes[0].text, "Zu früh?")
        XCTAssertEqual(notes[0].highlighted, "Die Lichter")
        XCTAssertEqual(notes[1].text, "Tide prüfen")
        XCTAssertNil(notes[2].author)
        // Offsets count UTF-16 code units, like the editor: the wave emoji is two.
        let ns = body as NSString
        XCTAssertEqual(ns.substring(with: NSRange(location: notes[0].from, length: notes[0].to - notes[0].from)),
                       "{==Die Lichter==}{>>@Gisela: Zu früh?<<}")
    }

    func testRemovingKeepsHighlightedText() {
        let body = "A {==B==}{>>c<<} D {>>e<<}F"
        let notes = CriticMarkup.notes(in: body, sceneID: "s", sceneTitle: "")
        XCTAssertEqual(CriticMarkup.removing(notes[0], from: body), "A B D {>>e<<}F")
        XCTAssertEqual(CriticMarkup.removing(notes[1], from: body), "A {==B==}{>>c<<} D F")
        XCTAssertNil(CriticMarkup.removing(notes[1], from: "anders"), "text changed meanwhile")
    }

    func testCommentSyntax() {
        XCTAssertEqual(CriticMarkup.comment("Zu lang\nfinde ich", author: "Gisela"), "{>>@Gisela: Zu lang finde ich<<}")
        XCTAssertEqual(CriticMarkup.comment("Gut", author: nil, around: "Satz"), "{==Satz==}{>>Gut<<}")
        XCTAssertEqual(CriticMarkup.comment("Gut", author: ""), "{>>Gut<<}")
        XCTAssertEqual(CriticMarkup.comment("Gut", author: "Gisela (Verlag: Test)"), "{>>@Gisela (Verlag Test): Gut<<}", "the name ends at the colon")
    }

    /// Where a comment on a passage goes, so that every comment can still be read afterwards.
    func testPlacingKeepsEveryCommentReadable() {
        func place(_ passage: String, in body: String) -> String {
            guard let range = PassageFinder.find(passage, in: body) else { return "nicht gefunden" }
            let edit = CriticMarkup.placing("Neu", author: "Gisela", at: range, in: body)
            return (body as NSString).replacingCharacters(in: NSRange(location: edit.range.lowerBound, length: edit.range.count), with: edit.text)
        }
        let new = "{>>@Gisela: Neu<<}"
        XCTAssertEqual(place("der Wind", in: "Es war der Wind."), "Es war {==der Wind==}\(new).")
        // A reply: the same passage once more.
        XCTAssertEqual(place("der Wind", in: "Es war {==der Wind==}{>>@Horst: Alt<<}."), "Es war {==der Wind==}{>>@Horst: Alt<<}\(new).")
        // Overlapping another comment's passage, from either side and around it.
        XCTAssertEqual(place("war der", in: "Es war {==der Wind==}{>>Alt<<}."), "Es war {==der Wind==}{>>Alt<<}\(new).")
        XCTAssertEqual(place("Wind hier", in: "Es war {==der Wind==}{>>Alt<<} hier."), "Es war {==der Wind==}{>>Alt<<} hier\(new).")
        XCTAssertEqual(place("Es war der Wind hier", in: "Es war {==der Wind==}{>>Alt<<} hier."), "Es war {==der Wind==}{>>Alt<<} hier\(new).")
        // Over several paragraphs: the first one's part.
        XCTAssertEqual(place("klopfte es. Niemand war da.", in: "Am Abend klopfte es.\n\nNiemand war da."), "Am Abend {==klopfte es.==}\(new)\n\nNiemand war da.")
        // Emphasis stays whole, or the comment goes behind.
        XCTAssertEqual(place("nicht der Wind", in: "Es war *nicht* der Wind."), "Es war {==*nicht* der Wind==}\(new).")
        XCTAssertEqual(place("war nicht", in: "Es war **nicht** der Wind."), "Es {==war **nicht**==}\(new) der Wind.")
        XCTAssertEqual(place("nicht", in: "Es war *nicht* der Wind."), "Es war *{==nicht==}\(new)* der Wind.")
        XCTAssertEqual(place("Wind kam", in: "Es war *der Wind* kam."), "Es war *der Wind* kam\(new).")
        XCTAssertEqual(place("der Wind", in: "Es war 🌊 *nicht* „der“ **Wind**"), "nicht gefunden")
        XCTAssertEqual(place("Wind", in: "🌊 Es war der Wind."), "🌊 Es war der {==Wind==}\(new).")
    }

    /// Which of many: the one with the text around it as it was.
    func testFindingTheRightOneOfMany() throws {
        let texts = [("a", "Der Bus kam. Lene sah den Bus an. Der Busfahrer nickte."), ("b", "Später fuhr noch ein Bus vorbei, dann keiner mehr.")]
        let finder = PassageFinder(texts)
        func place(_ passage: String, _ before: String, _ after: String) -> String? {
            finder.find(passage, surroundings: Surroundings(before: before, after: after)).map { "\($0.id)@\($0.range.lowerBound)" }
        }
        XCTAssertEqual(place("Bus", "Der Bus kam. Lene sah den ", " an. Der Busfahrer"), "a@26")
        XCTAssertEqual(place("Bus", "Später fuhr noch ein ", " vorbei"), "b@21")
        XCTAssertEqual(place("Bus", "Später fuhr wohl noch ein ", " vorbei, dann"), "b@21", "a word was taken out in front")
        XCTAssertNil(place("Bus", "Am Morgen wartete der leere ", " schon lange"), "that sentence is gone: not just any Bus")
        XCTAssertEqual(finder.find("Bus")?.range.lowerBound, 4, "knowing nothing, the first")
        XCTAssertEqual(PassageFinder([("a", "Der Busfahrer sah den Bus.")]).find("Bus")?.range.lowerBound, 22, "whole words first")
        // A long passage needs nothing around it.
        XCTAssertNotNil(place("fuhr noch ein Bus vorbei, dann keiner", "ganz anders als", "früher einmal"))
    }

    func testFindingPassagesDespiteTypography() {
        let prose = #"Er spuckte. "Wo ist der Wärter?", fragte sie -- es war *nicht* der Wind... {>>Notiz<<}Ende."#
        func found(_ passage: String) -> String? {
            PassageFinder.find(passage, in: prose).map { (prose as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
        }
        XCTAssertEqual(found("„Wo ist der Wärter?“, fragte sie"), #""Wo ist der Wärter?", fragte sie"#)
        XCTAssertEqual(found("sie – es war nicht der Wind…"), "sie -- es war *nicht* der Wind...")
        XCTAssertEqual(found("Wind… Ende"), "Wind... {>>Notiz<<}Ende", "comments in between are invisible")
        XCTAssertEqual(found("WO IST"), #"Wo ist"#)
        XCTAssertNil(found("kommt nicht vor"))
        XCTAssertNil(found("Er"), "too short to be meaningful")
    }
}

final class FeedbackTests: TempDirTestCase {
    func makeBook() async throws -> Book {
        let book = try await Book.create(at: temp.appendingPathComponent("Feedback.crea"), title: "Der Leuchtturm", author: "Erika Muster")
        var scene = try book.readScene(book.manifest.sceneIDs[0])
        scene.body = #"Der Wind kam von Westen. "Wo ist der Wärter?", fragte sie. {>>@Gisela: Zu direkt?<<}"# + "\n\n"
            + "Er spuckte ins Wasser. {==Die Lichter waren verschwunden.==}{>>TODO: Uhrzeit prüfen<<}\n"
        try book.writeScene(scene)
        let second = try book.addScene(toChapter: book.manifest.chapters[0].id, after: scene.id)
        var s2 = try book.readScene(second.id)
        s2.body = "Am Abend klopfte es an der Tür.\n"
        try book.writeScene(s2)
        try await book.saveVersion()
        return book
    }

    func testNotesAcrossTheBookAndRemoving() async throws {
        let book = try await makeBook()
        let notes = book.notes()
        XCTAssertEqual(notes.map(\.kind), [.comment, .todo])
        XCTAssertEqual(notes.map(\.sceneID), [book.manifest.sceneIDs[0], book.manifest.sceneIDs[0]])
        try book.removeNote(notes[1])
        XCTAssertTrue(try book.readScene(notes[1].sceneID).body.contains("Er spuckte ins Wasser. Die Lichter waren verschwunden.\n"))
        XCTAssertEqual(book.notes().count, 1)
    }

    /// A reader's comments carry the reader's name; the author's own don't.
    func testWhoseCommentsCarryAName() async throws {
        let book = try await makeBook()
        try await git(["config", "user.name", "Gisela Brandt"], in: book.url)
        let reader = await book.readerName(fallback: "Konto")
        XCTAssertEqual(reader, "Gisela Brandt")
        try await git(["config", "user.name", "erika"], in: book.url)
        let author = await book.readerName(fallback: "Konto")
        XCTAssertNil(author, "a first name is enough")
        try await git(["config", "user.name", ""], in: book.url)
        let account = await book.readerName(fallback: "Konto")
        XCTAssertEqual(account, "Konto", "no name in git: the account's")
        XCTAssertEqual(CriticMarkup.authorsLine(["Anna", "Ben", "Cem"]), "Anna, Ben und Cem")
    }

    /// "My book" (a pen name) stays on this device: the mark is in `.local/`, which git ignores.
    func testMarkingABookAsOnesOwn() async throws {
        let book = try await makeBook()
        XCTAssertFalse(CriticMarkup.OwnBookMark.isSet(in: book.url))
        try CriticMarkup.OwnBookMark.set(true, in: book.url)
        XCTAssertTrue(CriticMarkup.OwnBookMark.isSet(in: book.url))
        let status = try await git(["status", "--porcelain", "--untracked-files=all"], in: book.url)
        XCTAssertEqual(status, "", "never part of a version")
        try CriticMarkup.OwnBookMark.set(false, in: book.url)
        XCTAssertFalse(CriticMarkup.OwnBookMark.isSet(in: book.url))
        try CriticMarkup.OwnBookMark.set(false, in: book.url)
    }

    /// Keys another program wrote stay when Zadur saves the entry (Crea spec §8).
    func testFeedbackKeysOfOtherProgramsAreKept() async throws {
        let book = try await makeBook()
        var entry = try book.addFeedback(from: "Gisela", received: Date(timeIntervalSince1970: 1_795_000_000), refersTo: nil, text: "Gut.")
        let file = book.url.appendingPathComponent(entry.path)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("status: open\n"))
        try Data(text.replacingOccurrences(of: "status: open\n", with: "status: open\nleser-app-sterne: 4\n").utf8).write(to: file)
        entry = try XCTUnwrap(book.feedbackEntries().first)
        entry.isDone = true
        try book.saveFeedback(entry)
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(saved.contains("leser-app-sterne: 4"), saved)
        XCTAssertTrue(saved.contains("status: done"))
    }

    func testFeedbackEntriesWithAttachments() async throws {
        let book = try await makeBook()
        let photo = temp.appendingPathComponent("Ausdruck Seite 3.jpg")
        try Data("JPEG".utf8).write(to: photo)
        let day = Date(timeIntervalSince1970: 1_795_000_000)
        let first = try book.addFeedback(from: "Gisela", received: day, refersTo: "export/2026-11-20-pdf-manuskript",
                                         text: "Der Anfang zieht sich.\nAber das Ende!", attachments: [photo])
        XCTAssertEqual(first.attachments.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: book.url.appendingPathComponent(first.attachments[0]).path))
        XCTAssertTrue(first.id.contains("Gisela"))

        var second = try book.addFeedback(from: "Horst", received: day.addingTimeInterval(86_400), refersTo: nil, text: "Schön.")
        var entries = book.feedbackEntries()
        XCTAssertEqual(entries.map(\.from), ["Horst", "Gisela"], "newest first")
        XCTAssertEqual(entries[1], first, "round trip through the file")

        second.isDone = true
        try book.saveFeedback(second)
        entries = book.feedbackEntries()
        XCTAssertEqual(entries.map(\.from), ["Gisela", "Horst"], "open ones first")

        try book.deleteFeedback(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: book.url.appendingPathComponent(first.attachments[0]).path))
        XCTAssertEqual(book.feedbackEntries().map(\.from), ["Horst"])

        let saved = try await book.saveVersion()
        XCTAssertTrue(saved?.subject.contains("Feedback") == true)
    }

    /// Export to Word with comments, read them back, find their passages.
    func testWordRoundTrip() async throws {
        if !Exporter.missingTools(for: .docx).isEmpty { throw XCTSkip("needs pandoc") }
        let book = try await makeBook()
        var options = ExportOptions(format: .docx)
        options.commentsAsAnnotations = true
        let docx = try await Exporter.export(book, options: options, to: temp.appendingPathComponent("Rueck.docx"))

        let found = try WordDocument.comments(in: docx.file), comments = found.map(\.comment)
        XCTAssertEqual(comments.map(\.author), ["Gisela", "Erika Muster"])
        XCTAssertEqual(comments.map(\.text), ["Zu direkt?", "TODO: Uhrzeit prüfen"])
        XCTAssertEqual(comments[1].anchor, "Die Lichter waren verschwunden.")

        // The exported text had „…“; today's text has straight quotes – still found.
        let finder = PassageFinder(book.manifest.textIDs.map { ($0, (try? book.readScene($0).body) ?? "") })
        XCTAssertEqual(finder.find(comments[1].anchor)?.id, book.manifest.sceneIDs[0])
        XCTAssertNotNil(finder.find("„Wo ist der Wärter?“, fragte sie"))
        // A comment at a point (no passage): the words before it, right up to the point.
        XCTAssertTrue(comments[0].anchor.hasPrefix("der Wärter?") && comments[0].anchor.hasSuffix(", fragte sie."), comments[0].anchor)

        // The export's version of the scene can be compared with today.
        let version = await book.version(ofScene: book.manifest.sceneIDs[0], at: docx.stamp.commit)
        XCTAssertNotNil(version)
    }

    /// Zadur's own export, commented in LibreOffice and sent back; the text has changed since.
    func testPuttingAReturnedFilesCommentsBack() async throws {
        let book = try await makeBook()
        let file = try XCTUnwrap(Bundle.module.url(forResource: "Rueckgabe", withExtension: "docx", subdirectory: "Fixtures"))
        let comments = try WordDocument.comments(in: file).map(\.comment)
        let entry = try book.addFeedback(from: "Gisela", refersTo: nil, text: "", attachments: [file], wordComments: comments)
        XCTAssertEqual(entry.openComments.count, 4)
        let texts = [("eins", "Lene nahm den Bus. Lene kam an. Der Bus hielt am See."), ("zwei", "Der Bus fuhr gleich weiter. Dann war es still.\n\nAm Abend klopfte es.\n\nNiemand *war* da. Ende.\n\nDie Pforte stand offen.")]
        let placement = CommentPlacement([0, 1, 2, 3], of: entry, surroundings: book.feedback.surroundings(of: entry), in: texts)
        XCTAssertEqual(placement.placed, [0, 2])
        XCTAssertEqual(placement.missing, [1, 3], "„Der Bus fuhr weiter.“ and „Tür stand offen“ were rewritten")
        XCTAssertEqual(placement.texts.map(\.text), [
            "Lene nahm den Bus. Lene kam an. Der {==Bus==}{>>@Gisela: Nur das Wort Zweiter Absatz<<} hielt am See.",
            "Der Bus fuhr gleich weiter. Dann war es still.\n\nAm {==Abend klopfte es.==}{>>@Gisela: Zwei Absätze<<}\n\nNiemand *war* da. Ende.\n\nDie Pforte stand offen.",
        ])
        let last = try XCTUnwrap(placement.last)
        XCTAssertEqual(last.id, "zwei")
        XCTAssertEqual((placement.texts[1].text as NSString).substring(with: NSRange(location: last.range.lowerBound, length: last.range.count)),
                       "{==Abend klopfte es.==}{>>@Gisela: Zwei Absätze<<}")
        try book.feedback.markPlaced(placement.placed, of: entry)
        XCTAssertEqual(book.feedbackEntries().first?.wordComments.map(\.placed), [true, false, true, false])
    }

    /// The same remark on the same word at two places: each at its own.
    func testEqualCommentsGoToTheirOwnPlaces() throws {
        let book = temp.appendingPathComponent("Buch.crea"), folder = FeedbackFolder(book: book)
        let docx = try WordFile(body: """
            <w:p>\(WordFile.text("Da war es plötzlich still. Und "))\(WordFile.commented("plötzlich", 1))\(WordFile.text(" kam der Wind. "))\(WordFile.commented("plötzlich", 2))\(WordFile.text(" rief Lene."))</w:p>
            """, comments: [(1, "Gisela", "Wiederholung"), (2, "Gisela", "Wiederholung")]).write(to: temp.appendingPathComponent("Zurück.docx"))
        let comments = try WordDocument.comments(in: docx).map(\.comment)
        XCTAssertEqual(comments.count, 2)
        XCTAssertEqual(comments[0], comments[1])
        let entry = try folder.add(from: "Gisela", refersTo: nil, text: "", attachments: [docx], wordComments: comments)
        let text = "Da war es plötzlich still. Und plötzlich kam der Wind. Plötzlich rief Lene."
        let around = folder.surroundings(of: entry)
        let second = CommentPlacement([1], of: entry, surroundings: around, in: [("a", text)])
        XCTAssertEqual(second.texts.first?.text, "Da war es plötzlich still. Und plötzlich kam der Wind. {==Plötzlich==}{>>@Gisela: Wiederholung<<} rief Lene.")
        try folder.markPlaced([1], of: entry)
        let saved = try XCTUnwrap(folder.entry(entry.id))
        XCTAssertEqual(saved.wordComments.map(\.placed), [false, true])
        let both = CommentPlacement([0, 1], of: entry, surroundings: around, in: [("a", text)])
        XCTAssertEqual(both.texts.first?.text, "Da war es plötzlich still. Und {==plötzlich==}{>>@Gisela: Wiederholung<<} kam der Wind. {==Plötzlich==}{>>@Gisela: Wiederholung<<} rief Lene.")
    }

    /// An entry may come from others: no path in it leads out of the attachments' folder.
    func testAttachmentsStayInTheirFolder() throws {
        let book = temp.appendingPathComponent("Buch.crea"), folder = FeedbackFolder(book: book)
        var entry = try folder.add(from: "Gisela", refersTo: nil, text: "Gut.")
        let precious = book.appendingPathComponent("manuscript.yaml"), outside = temp.appendingPathComponent("wichtig.txt")
        for file in [precious, outside] { try Data("da".utf8).write(to: file) }
        entry.attachments = ["manuscript.yaml/../../manuscript.yaml", "feedback/attachments/../../manuscript.yaml", "../../../wichtig.txt", outside.path, "..", ".", "", "feedback/attachments/"]
        try folder.save(entry)
        let loaded = try XCTUnwrap(folder.entries().first)
        XCTAssertEqual(loaded.attachments.compactMap(folder.attachment), [])
        try folder.delete(loaded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: precious.path) && FileManager.default.fileExists(atPath: outside.path))
        XCTAssertEqual(folder.entries(), [])
        // As Zadur writes it, and as the Crea spec has it: only the name.
        XCTAssertEqual(folder.attachment("feedback/attachments/Foto.jpg"), folder.attachment("Foto.jpg"))
    }

    /// Two photos of the same name both come along, and what can't be copied leaves nothing behind.
    func testAttachmentsWithTheSameName() throws {
        let folder = FeedbackFolder(book: temp.appendingPathComponent("Buch.crea")), fm = FileManager.default
        var photos: [URL] = []
        for (index, place) in ["a", "b"].enumerated() {
            let file = temp.appendingPathComponent("\(place)/Foto.jpg")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Bild \(index)".utf8).write(to: file)
            photos.append(file)
        }
        let entry = try folder.add(from: "", refersTo: nil, text: "", attachments: photos)
        XCTAssertEqual(entry.attachments.map { FeedbackFolder.displayName(ofAttachment: $0, in: entry) }, ["Foto.jpg", "Foto-2.jpg"])
        XCTAssertEqual(entry.attachments.compactMap(folder.attachment).compactMap { fm.contents(atPath: $0.path) }, [Data("Bild 0".utf8), Data("Bild 1".utf8)])
        XCTAssertThrowsError(try folder.add(from: "Horst", refersTo: nil, text: "", attachments: [photos[0], temp.appendingPathComponent("fehlt.jpg")]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.book.appendingPathComponent(FeedbackEntry.attachmentsFolder).path).count, 2)
        XCTAssertEqual(folder.entries().count, 1)
    }
}
