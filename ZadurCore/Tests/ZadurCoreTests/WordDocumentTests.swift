import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// A small Word file made here: the parts and their names as Word writes them.
struct WordFile {
    static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    var body: String
    var comments: [(id: Int, author: String, text: String)]
    var namespace = WordFile.word
    var textPart = "word/document.xml"
    var commentsTarget: String? = "comments.xml"
    /// In front of the text's root element.
    var prolog = ""

    static func text(_ text: String) -> String { "<w:r><w:t xml:space=\"preserve\">\(text)</w:t></w:r>" }
    static func commented(_ passage: String, _ id: Int) -> String {
        "<w:commentRangeStart w:id=\"\(id)\"/>\(text(passage))<w:commentRangeEnd w:id=\"\(id)\"/><w:r><w:commentReference w:id=\"\(id)\"/></w:r>"
    }

    func write(to file: URL) throws -> URL {
        let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        let rels = { (entries: String) in "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(entries)</Relationships>" }
        let names = (textPart as NSString)
        let zip = try ZipWriter(creating: file)
        try zip.add("[Content_Types].xml", Data("<Types/>".utf8))
        try zip.add("_rels/.rels", Data(rels("<Relationship Id=\"r1\" Type=\"\(types)officeDocument\" Target=\"/\(textPart)\"/>").utf8))
        try zip.add("\(names.deletingLastPathComponent)/_rels/\(names.lastPathComponent).rels", Data(rels(
            "<Relationship Id=\"r0\" Type=\"http://schemas.microsoft.com/office/2011/relationships/commentsExtended\" Target=\"commentsExtended.xml\"/>"
            + (commentsTarget.map { "<Relationship Id=\"r1\" Type=\"\(types)comments\" Target=\"\($0)\"/>" } ?? "")).utf8))
        try zip.add(textPart, Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>\(prolog)
            <w:document xmlns:w="\(namespace)" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><w:body>\(body)</w:body></w:document>
            """.utf8))
        let list = comments.map { "<w:comment w:id=\"\($0.id)\" w:author=\"\($0.author)\" w:initials=\"x\"><w:p><w:r><w:annotationRef/></w:r>\($0.text.hasPrefix("<") ? $0.text : Self.text($0.text))</w:p></w:comment>" }.joined()
        if commentsTarget != nil { try zip.add("word/comments.xml", Data("<w:comments xmlns:w=\"\(namespace)\">\(list)</w:comments>".utf8)) }
        try zip.close()
        return file
    }
}

final class WordDocumentTests: TempDirTestCase {
    private func read(_ file: WordFile) throws -> [WordDocument.Found] {
        try WordDocument.comments(in: file.write(to: temp.appendingPathComponent("\(UUID().uuidString).docx")))
    }

    private func anchors(_ body: String, _ ids: Int...) throws -> [String] {
        try read(WordFile(body: body, comments: ids.map { ($0, "Gisela", "Nr. \($0)") })).map(\.comment.anchor)
    }

    /// LibreOffice's: a word, a point (which Pandoc leaves out), two paragraphs, tracked changes.
    func testAFileFromLibreOffice() throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "Rueckgabe", withExtension: "docx", subdirectory: "Fixtures"))
        let found = try WordDocument.comments(in: file)
        XCTAssertEqual(found.map(\.comment), [
            WordComment(author: "Gisela", text: "Nur das Wort Zweiter Absatz", anchor: "Bus"),
            WordComment(author: "Horst", text: "Ohne Markierung", anchor: "Der Bus fuhr weiter."),
            WordComment(author: "Gisela", text: "Zwei Absätze", anchor: "Abend klopfte es. Niemand war da."),
            WordComment(author: "Gisela", text: "Mit Änderungen", anchor: "Tür stand offen"),
        ])
        XCTAssertEqual(found[0].before, "Kapitel 1\nLene kam an. Der ")
        XCTAssertTrue(found[0].after.hasPrefix(" hielt am See.\nDer Bus fuhr weiter."))
        XCTAssertTrue(found[3].before.hasSuffix("Die alte "), "what the reader struck out was in the writer's text")
    }

    /// Word splits a sentence into runs as it likes, and has the same text twice for old programs.
    func testWordsOwnHabits() throws {
        XCTAssertEqual(try anchors("""
            <w:p><w:pPr><w:tabs><w:tab w:val="left" w:pos="1"/></w:tabs></w:pPr><w:commentRangeStart w:id="5"/>\(WordFile.text("Über"))<w:proofErr w:type="spellStart"/>\
            \(WordFile.text("setzt &amp; "))<w:r><w:t>still</w:t><w:tab/><w:t>hier</w:t><w:br/><w:t>E</w:t><w:noBreakHyphen/><w:t>Mail</w:t></w:r><w:commentRangeEnd w:id="5"/></w:p>
            """, 5), ["Übersetzt & still hier E-Mail"])
        XCTAssertEqual(try anchors("""
            <w:p><w:commentRangeStart w:id="1"/>\(WordFile.text("vorn "))<w:r><mc:AlternateContent><mc:Choice><w:t>einmal</w:t><a:t>Bild</a:t></mc:Choice>\
            <mc:Fallback><w:t>zweimal</w:t></mc:Fallback></mc:AlternateContent></w:r><w:commentRangeEnd w:id="1"/></w:p>
            """, 1), ["vorn einmal"])
    }

    /// The passage as the writer's text has it, whatever the reader changed around it.
    func testTrackedChanges() throws {
        XCTAssertEqual(try anchors("""
            <w:p><w:commentRangeStart w:id="1"/>\(WordFile.text("Der "))<w:del w:id="9"><w:r><w:delText>kalte</w:delText></w:r></w:del><w:ins w:id="8">\(WordFile.text("eisige"))</w:ins>\
            <w:moveTo w:id="7">\(WordFile.text(" ganz"))</w:moveTo><w:moveFrom w:id="6">\(WordFile.text(" starke"))</w:moveFrom>\(WordFile.text(" Wind"))<w:commentRangeEnd w:id="1"/></w:p>
            """, 1), ["Der kalte starke Wind"])
        // On a word the reader put in: the writer's words before it.
        XCTAssertEqual(try anchors("<w:p>\(WordFile.text("Es war der "))<w:ins w:id=\"8\">\(WordFile.commented("laute", 1))</w:ins>\(WordFile.text("Wind."))</w:p>", 1), ["Es war der"])
        // The comment itself as it reads now.
        let own = "<w:del w:id=\"1\"><w:r><w:delText>Nein</w:delText></w:r></w:del><w:ins w:id=\"2\">\(WordFile.text("Ja"))</w:ins>"
        XCTAssertEqual(try read(WordFile(body: "<w:p>\(WordFile.commented("Wort", 1))</w:p>", comments: [(1, "G", own)])).map(\.comment.text), ["Ja"])
    }

    func testCommentsAtAPoint() throws {
        let mark = "<w:r><w:commentReference w:id=\"1\"/></w:r>"
        XCTAssertEqual(try anchors("<w:p>\(WordFile.text("Eins zwei drei vier fünf"))\(mark)\(WordFile.text(" sechs"))</w:p>", 1), ["zwei drei vier fünf"])
        XCTAssertEqual(try anchors("<w:p>\(WordFile.text("Davor."))</w:p><w:p>\(mark)\(WordFile.text("Eins zwei drei vier fünf"))</w:p>", 1), ["Eins zwei drei vier"])
        XCTAssertEqual(try anchors("<w:p>\(mark)</w:p>", 1), [""])
    }

    /// Replies have the same passage; comments without a place and empty ones; the order is the text's.
    func testOrderAndLeftovers() throws {
        let body = "<w:p><w:commentRangeStart w:id=\"3\"/><w:commentRangeStart w:id=\"4\"/>\(WordFile.text("Zuerst"))<w:commentRangeEnd w:id=\"3\"/><w:commentRangeEnd w:id=\"4\"/> \(WordFile.commented("dann", 1))</w:p>"
        let found = try read(WordFile(body: body, comments: [(0, "Horst", "In der Fußnote"), (1, "Horst", "Zwei"), (2, "Horst", " "), (3, "Gisela", "Eins"), (4, "Horst", "Antwort")]))
        XCTAssertEqual(found.map(\.comment.text), ["Eins", "Antwort", "Zwei", "In der Fußnote"])
        XCTAssertEqual(found.map(\.comment.anchor), ["Zuerst", "Zuerst", "dann", ""])
    }

    /// Other names for the parts (Word online's document2.xml), the strict edition's namespace, no comments.
    func testOtherEditions() throws {
        let body = "<w:p>\(WordFile.commented("Wort", 1))</w:p>", comments = [(id: 1, author: "G", text: "Gut")]
        XCTAssertEqual(try read(WordFile(body: body, comments: comments, textPart: "word/document2.xml")).count, 1)
        XCTAssertEqual(try read(WordFile(body: body, comments: comments, namespace: "http://purl.oclc.org/ooxml/wordprocessingml/main", commentsTarget: "/word/comments.xml")).count, 1)
        XCTAssertEqual(try read(WordFile(body: body, comments: [], commentsTarget: nil)), [])
    }

    func testWhatIsntAWordFile() throws {
        func problem(_ name: String, _ data: Data) throws -> WordDocument.Problem? {
            let file = temp.appendingPathComponent(name)
            try data.write(to: file)
            do { _ = try WordDocument.comments(in: file); return nil } catch { return error as? WordDocument.Problem }
        }
        XCTAssertEqual(try problem("Notiz.docx", Data("Nur Text".utf8)), .notWord("Notiz.docx"))
        XCTAssertEqual(try problem("Leer.docx", Data()), .notWord("Leer.docx"))
        XCTAssertEqual(try problem("Alt.docx", Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + Array(repeating: 0, count: 600))), .oldOrLocked("Alt.docx"))
        let other = temp.appendingPathComponent("Tabelle.docx"), zip = try ZipWriter(creating: other)
        try zip.add("xl/workbook.xml", Data("<a/>".utf8))
        try zip.close()
        XCTAssertThrowsError(try WordDocument.comments(in: other)) { XCTAssertEqual($0 as? WordDocument.Problem, .notWord("Tabelle.docx")) }
        // Broken XML, and one that defines its own entities (they can grow without end).
        let broken = try WordFile(body: "<w:p>", comments: [(1, "G", "Gut")]).write(to: temp.appendingPathComponent("Kaputt.docx"))
        XCTAssertThrowsError(try WordDocument.comments(in: broken)) { XCTAssertEqual($0 as? WordDocument.Problem, .damaged("Kaputt.docx")) }
        let growing = try WordFile(body: "<w:p>\(WordFile.text("&lol;"))</w:p>", comments: [(1, "G", "Gut")], prolog: "<!DOCTYPE d [<!ENTITY lol \"lol\">]>")
            .write(to: temp.appendingPathComponent("Waechst.docx"))
        XCTAssertThrowsError(try WordDocument.comments(in: growing)) { XCTAssertEqual($0 as? WordDocument.Problem, .damaged("Waechst.docx")) }
    }
}
