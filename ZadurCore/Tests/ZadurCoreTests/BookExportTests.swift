import CoreText
import PDFKit
import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// Zadur's own export, without Pandoc and Typst: what Zadur mobile uses.
final class BookExportTests: TempDirTestCase {
    /// A book in memory: its scenes by their ID.
    func content(_ manifest: Manifest, _ scenes: [String: SceneFile]) -> BookContent {
        BookContent(manifest: manifest, folder: temp) { id in
            guard let scene = scenes[id] else { throw CocoaError(.fileNoSuchFile) }
            return scene
        }
    }

    func stamp() -> ExportStamp {
        ExportStamp(commit: "abcdef1234567", date: Date(timeIntervalSince1970: 1_795_000_000), versionName: "Hauptfassung", words: 1234)
    }

    /// Two chapters, three scenes, a comment, a TODO, a quote, book pages and a licence.
    func sample(parts: Bool = false) -> BookContent {
        let chapters = [Chapter(id: "c1", title: "Ankunft", sceneIDs: ["s1", "s2", "leer"]), Chapter(id: "c2", title: "Die Flut & das Meer", sceneIDs: ["s3"])]
        var manifest = Manifest(title: "Der Leuchtturm", authors: ["Erika Muster"], language: "de",
                                structure: parts ? [.part(Part(id: "p1", title: "Erster Teil", chapters: [chapters[0]])), .part(Part(id: "p2", title: "Zweiter Teil", chapters: [chapters[1]]))]
                                    : chapters.map { .chapter($0) })
        manifest.front = [BookPage(.dedication, sceneID: "w"), BookPage(.epigraph, sceneID: "m")]
        manifest.back = [BookPage(.afterword, sceneID: "n"), BookPage(.acknowledgements, sceneID: "d")]
        manifest.license = "CC-BY-SA-4.0"
        manifest.rights = "© 2026 Erika Muster\nUmschlag: Paul Beispiel"
        return content(manifest, [
            "s1": SceneFile(id: "s1", body: #"""
            Der Wind kam von Westen. "Wo ist der Wärter?", fragte sie. {>>@Gisela: Zu direkt?<<}

            Er spuckte ins Wasser. {==Die Lichter waren *verschwunden*.==}{>>TODO: Uhrzeit prüfen<<}

            ***

            Erst später verstand sie... es war *nicht* der **Wind**.
            """#, title: "Am Anleger"),
            "s2": SceneFile(id: "s2", body: "Am Abend klopfte es. 'Herein', rief sie -- und erschrak.\n"),
            "leer": SceneFile(id: "leer", body: "", title: "Nur geplant"),
            "s3": SceneFile(id: "s3", body: "Das Wasser stieg. Am Pegel hing ein Schild:\n\n> Pegel: 4,20 Meter.\n>\n> *Tendenz steigend.*\n\nMehr stand da nicht.\n"),
            "w": SceneFile(id: "w", body: "Für Mia, die den Leuchtturm kannte.\n"),
            "m": SceneFile(id: "m", body: "Das Meer gibt nichts zurück, \\\nes nimmt nur.\n\n– Sprichwort\n"),
            "n": SceneFile(id: "n", body: "Den Leuchtturm gibt es nicht. {>>stimmt das?<<}\n"),
            "d": SceneFile(id: "d", body: ""),
        ])
    }

    func document(_ body: String, _ options: ExportOptions = ExportOptions(format: .epub)) -> BookDocument {
        let manifest = Manifest(title: "T", authors: ["A"], language: "de", structure: [.chapter(Chapter(id: "c", title: "K", sceneIDs: ["s"]))])
        return BookDocument(content(manifest, ["s": SceneFile(id: "s", body: body)]), options: options, stamp: stamp())
    }

    func export(_ content: BookContent, _ options: ExportOptions, _ name: String = "Export") throws -> URL {
        let file = temp.appendingPathComponent("\(name)-\(options.format.rawValue).\(options.format.fileExtension)")
        try BookExport.write(content, options: options, stamp: stamp(), to: file)
        return file
    }

    func part(_ zip: URL, _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(try ZipArchive.Reader(zip).contents(of: name, atMost: 64 << 20), name), as: UTF8.self)
    }

    // MARK: Reading the book

    func testOutline() {
        let outline = BookOutline(sample(parts: true), options: ExportOptions(format: .epub))
        XCTAssertEqual(outline.sections.map(\.name), ["Widmung", "Motto", "Erster Teil", "Ankunft", "Zweiter Teil", "Die Flut & das Meer", "Nachwort"])
        XCTAssertEqual(outline.sections.map(\.heading), [nil, nil, "Erster Teil", "Ankunft", "Zweiter Teil", "Die Flut & das Meer", "Nachwort"])
        XCTAssertEqual(outline.sections.map(\.level), [1, 1, 1, 2, 1, 2, 1])
        XCTAssertEqual(outline.sections[3].scenes.count, 2, "a scene that's only planned isn't in the book")
        var titles = ExportOptions(format: .epub)
        titles.sceneTitles = true
        XCTAssertEqual(BookOutline(sample(), options: titles).sections[2].scenes.map(\.title), ["Am Anleger", nil, "Nur geplant"])
    }

    func testMarkdownBlocks() {
        let blocks = document("""
        Ein *kursives* und **fettes** Wort, ***beides***, ~~weg~~ und `code`.

        > Zitat eins.
        >
        > Zitat zwei.

        * * *

        3. drei
        4. vier

        - Punkt
          - innen

        Zeile eins \\
        Zeile zwei
        noch zwei, siehe [hier](https://example.org/a) und [leer]().

        # Überschrift

        | A | B |
        |---|---|
        | 1 | 2 |

        <div>weg</div>

        Mit <b>HTML</b> darin.
        """).sections[0].blocks
        XCTAssertEqual(blocks, [
            .paragraph([.text("Ein "), .text("kursives", .italic), .text(" und "), .text("fettes", .bold), .text(" Wort, "), .text("beides", [.italic, .bold]),
                        .text(", "), .text("weg", .strike), .text(" und "), .text("code", .code), .text(".")]),
            .quote([.paragraph([.text("Zitat eins.")]), .paragraph([.text("Zitat zwei.")])]),
            .sceneBreak,
            .list(from: 3, items: [[.paragraph([.text("drei")])], [.paragraph([.text("vier")])]]),
            .list(from: nil, items: [[.paragraph([.text("Punkt")]), .list(from: nil, items: [[.paragraph([.text("innen")])]])]]),
            .paragraph([.text("Zeile eins "), .lineBreak, .text("Zeile zwei"), .text(" "), .text("noch zwei, siehe "),
                        .text("hier", link: URL(string: "https://example.org/a")), .text(" und leer.")]),
            .heading([.text("Überschrift")]),
            .paragraph([.text("A"), .text(" | "), .text("B")]),
            .paragraph([.text("1"), .text(" | "), .text("2")]),
            .paragraph([.text("Mit "), .text("HTML"), .text(" darin.")]),
        ])
    }

    func testUnusualMarkupLosesNoText() {
        // Seen in a real manuscript's early version, and footnotes: their Markdown is kept as text.
        let blocks = document("Ein Satz.[<!-- [^1] -->]()\n\n[^1]: Wort\n\nText[^2] geht weiter.\n\n[^2]: Eine Anmerkung.\n\n![Ein Bild](fehlt.png)\n\nEnde.\n").sections[0].blocks
        let text = blocks.map { if case .paragraph(let inlines) = $0 { inlines.plainText } else { "?" } }
        XCTAssertEqual(text, ["Ein Satz.", "[^1]: Wort", "Text[^2] geht weiter.", "[^2]: Eine Anmerkung.", "Ein Bild", "Ende."])
    }

    func testCommentsKeepTheirPlace() {
        var options = ExportOptions(format: .docx)
        options.commentsAsAnnotations = true
        let book = document("Eins {==zwei *drei*==}{>>@Gisela: warum \"drei\"?<<} vier.\n\n{>>TODO: mehr<<}\n\nFünf\u{E000}.\n", options)
        XCTAssertEqual(book.comments, [.init(author: "Gisela", text: "warum »drei«?"), .init(author: "A", text: "TODO: mehr")])
        XCTAssertEqual(book.sections[0].blocks, [
            .paragraph([.text("Eins "), .commentStart(0), .text("zwei "), .text("drei", .italic), .commentEnd(0), .text(" vier.")]),
            .paragraph([.commentStart(1), .commentEnd(1), .text("Fünf.")]),
        ], "a comment on a line of its own goes to the next paragraph; a character that isn't one goes")
        // Without comments nothing of them is left, the highlighted text is.
        XCTAssertEqual(document("Eins {==zwei==}{>>weg<<}.\n\n{>>TODO: mehr<<}\n").sections[0].blocks, [.paragraph([.text("Eins zwei.")])])
    }

    // MARK: ePUB

    func testEPUB() throws {
        try write("p { color: teal; }", to: "eigen.css")
        var content = sample()
        var manifest = content.manifest
        manifest.epubCSS = "eigen.css"
        content = BookContent(manifest: manifest, folder: temp, readScene: content.readScene)
        let file = try export(content, ExportOptions(format: .epub))

        let data = try Data(contentsOf: file)
        XCTAssertEqual(String(decoding: data[30..<58], as: UTF8.self), "mimetypeapplication/epub+zip", "the type comes first, as it is")
        let entries = try ZipArchive.Reader(file).entries.map(\.name)
        for name in entries where name.hasSuffix(".xhtml") || name.hasSuffix(".opf") || name.hasSuffix(".ncx") || name.hasSuffix(".xml") {
            XCTAssertNoThrow(try XMLDocument(xmlString: try part(file, name)), name)
        }
        let arrival = try part(file, "EPUB/text/ch003.xhtml")
        XCTAssertTrue(arrival.contains("<section class=\"level1\" epub:type=\"chapter\">\n<h1>Ankunft</h1>\n<p>Der Wind kam von Westen. »Wo ist der Wärter?«, fragte sie.</p>"), arrival)
        XCTAssertTrue(arrival.contains("<em>nicht</em> der <strong>Wind</strong>"))
        XCTAssertEqual(arrival.components(separatedBy: "<p class=\"scene-break\">⁂</p>").count, 3, "the rule in the scene and the one between the scenes")
        XCTAssertFalse(arrival.contains("Gisela") || arrival.contains("TODO") || arrival.contains("{"), "comments are gone")
        let flood = try part(file, "EPUB/text/ch004.xhtml")
        XCTAssertTrue(flood.contains("<h1>Die Flut &amp; das Meer</h1>"))
        XCTAssertTrue(flood.contains("<blockquote>\n<p>Pegel: 4,20 Meter.</p>\n<p><em>Tendenz steigend.</em></p>\n</blockquote>"))
        let dedication = try part(file, "EPUB/text/ch001.xhtml")
        XCTAssertTrue(dedication.contains("epub:type=\"dedication\"") && dedication.contains("<h1 class=\"zadur-hidden zadur-dedication\">Widmung</h1>"))
        XCTAssertTrue(try part(file, "EPUB/text/ch002.xhtml").contains("zurück, <br />\nes nimmt nur."))
        let nav = try part(file, "EPUB/nav.xhtml")
        XCTAssertFalse(nav.contains("Widmung") || nav.contains("Motto"))
        XCTAssertTrue(nav.contains("Nachwort") && nav.contains("Über diese Ausgabe") && !nav.contains("Danksagung"))
        let colophon = try part(file, "EPUB/text/ch006.xhtml")
        XCTAssertTrue(colophon.contains("© 2026 Erika Muster<br />\nUmschlag: Paul Beispiel") && colophon.contains("Fassung abcdef1 vom"))
        XCTAssertTrue(colophon.contains("<a href=\"https://creativecommons.org/licenses/by-sa/4.0/deed.de\">"))
        let opf = try part(file, "EPUB/content.opf")
        XCTAssertTrue(opf.contains("<dc:rights>© 2026 Erika Muster · Umschlag: Paul Beispiel · Lizenz: CC BY-SA 4.0"))
        for name in entries where name.hasPrefix("EPUB/") && !name.hasSuffix("content.opf") {
            XCTAssertTrue(opf.contains("href=\"\(name.dropFirst(5))\""), "\(name) is in the package's list")
        }
        let css = try part(file, "EPUB/styles/stylesheet1.css")
        XCTAssertTrue(css.hasPrefix("p { color: teal; }") && css.contains("p.scene-break"), "the book's own stylesheet first, then Zadur's")
        XCTAssertEqual(try Data(contentsOf: export(content, ExportOptions(format: .epub), "Nochmal")), data, "the same version is the same file")
    }

    func testEPUBWithPartsAndCover() throws {
        try CoverTests.image(.png, at: temp.appendingPathComponent("cover.png"))
        let book = sample(parts: true)
        var manifest = book.manifest
        manifest.cover = "cover.png"
        let file = try export(BookContent(manifest: manifest, folder: temp, readScene: book.readScene), ExportOptions(format: .epub))
        XCTAssertEqual(try ZipArchive.Reader(file).contents(of: "EPUB/media/cover.png", atMost: 1 << 24), try Data(contentsOf: temp.appendingPathComponent("cover.png")))
        XCTAssertTrue(try part(file, "EPUB/content.opf").contains("properties=\"cover-image\""))
        XCTAssertNoThrow(try XMLDocument(xmlString: try part(file, "EPUB/text/cover.xhtml")))
        let nav = try XMLDocument(xmlString: try part(file, "EPUB/nav.xhtml"))
        let inner = try nav.nodes(forXPath: "//*[local-name()='nav'][1]/*[local-name()='ol']/*[local-name()='li']/*[local-name()='ol']/*[local-name()='li']")
        XCTAssertEqual(inner.compactMap(\.stringValue), ["Ankunft", "Die Flut & das Meer"], "the chapters are under their parts")
        XCTAssertTrue(try part(file, "EPUB/text/ch004.xhtml").contains("<h2>Ankunft</h2>"))
    }

    // MARK: Word

    func testWord() throws {
        var options = ExportOptions(format: .docx)
        options.commentsAsAnnotations = true
        let file = try export(sample(), options)
        for name in try ZipArchive.Reader(file).entries.map(\.name) where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            XCTAssertNoThrow(try XMLDocument(xmlString: try part(file, name)), name)
        }
        let document = try part(file, "word/document.xml")
        for style in ["Title", "Author", "Date", "Impressum", "Widmung", "Motto", "Heading1", "FirstParagraph", "BodyText", "Szenenwechsel", "BlockText"] {
            XCTAssertTrue(document.contains("<w:pStyle w:val=\"\(style)\" />"), style)
            XCTAssertTrue(try part(file, "word/styles.xml").contains("w:styleId=\"\(style)\""), "\(style) is a style of the file")
        }
        XCTAssertTrue(document.contains("Fassung abcdef1"))
        XCTAssertTrue(document.contains("<w:pStyle w:val=\"Widmung\" /><w:pageBreakBefore />"))
        XCTAssertTrue(document.contains("<w:pStyle w:val=\"Heading1\" /><w:pageBreakBefore /></w:pPr><w:r><w:t xml:space=\"preserve\">Ankunft"), "the story begins on a page after the motto")
        XCTAssertTrue(try part(file, "word/styles.xml").contains("<w:lang w:val=\"de-DE\""), "Word checks the spelling in the book's language")

        // Read back as feedback: the comments, at their passages.
        let found = try WordDocument.comments(in: file)
        XCTAssertEqual(found.map(\.comment.text), ["Zu direkt?", "TODO: Uhrzeit prüfen", "stimmt das?"])
        XCTAssertEqual(found.map(\.comment.author), ["Gisela", "Erika Muster", "Erika Muster"])
        XCTAssertFalse(document.contains("{"))

        options.commentsAsAnnotations = false
        XCTAssertTrue(try WordDocument.comments(in: export(sample(), options, "ohne")).isEmpty)
    }

    func testWordListsAndLinks() throws {
        let manifest = Manifest(title: "T", authors: ["A"], language: "en", structure: [.chapter(Chapter(id: "c", title: "K", sceneIDs: ["s"]))])
        let body = "1. a\n2. b\n\nText\n\n1. c\n\n- d\n  - e\n\n[Link](https://example.org/?a=1&b=2)\n\n```\nx < y\n  z\n```\n"
        let file = try export(content(manifest, ["s": SceneFile(id: "s", body: body)]), ExportOptions(format: .docx))
        let numbering = try part(file, "word/numbering.xml")
        XCTAssertEqual(numbering.components(separatedBy: "<w:num ").count - 1, 4, "each list counts by itself")
        XCTAssertTrue(try part(file, "word/_rels/document.xml.rels").contains("Target=\"https://example.org/?a=1&amp;b=2\""))
        XCTAssertFalse(try part(file, "word/_rels/document.xml.rels").contains("http://example.com\""), "the template's sample link is gone")
        XCTAssertTrue(try part(file, "word/document.xml").contains("x &lt; y"))
    }

    /// Pandoc reads our files without a complaint and finds the same text (Mac with Pandoc only).
    func testPandocReadsOurFiles() throws {
        guard let pandoc = Exporter.tool("pandoc") else { throw XCTSkip("needs pandoc") }
        func plain(_ file: URL, _ arguments: [String] = []) throws -> String {
            let process = Process(), output = Pipe()
            process.executableURL = pandoc
            process.arguments = ["--fail-if-warnings", "--to=plain", "--wrap=none", file.path] + arguments
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, file.lastPathComponent)
            return String(decoding: data, as: UTF8.self)
        }
        for parts in [false, true] {
            for format in [ExportFormat.epub, .docx] {
                let text = try plain(export(sample(parts: parts), ExportOptions(format: format), "pandoc\(parts)"))
                for passage in ["Für Mia, die den Leuchtturm kannte.", "es nimmt nur.", "»Wo ist der Wärter?«", "Die Lichter waren", "›Herein‹, rief sie – und erschrak.",
                                "Die Flut & das Meer", "Tendenz steigend.", "Den Leuchtturm gibt es nicht."] {
                    XCTAssertTrue(text.contains(passage), "\(format.rawValue): \(passage)")
                }
                XCTAssertFalse(text.contains("Uhrzeit"))
            }
        }
    }

    // MARK: PDF

    func pdf(_ content: BookContent, _ format: ExportFormat, _ name: String = "Export", sceneTitles: Bool = false) throws -> PDFDocument {
        var options = ExportOptions(format: format)
        options.sceneTitles = sceneTitles
        return try XCTUnwrap(PDFDocument(url: export(content, options, name)))
    }

    /// The page (from 1) `text` is on.
    func page(of text: String, in document: PDFDocument) -> Int? {
        (0..<document.pageCount).first { document.page(at: $0)?.string?.contains(text) == true }.map { $0 + 1 }
    }

    func testBookPDF() throws {
        let document = try pdf(sample(), .pdfBook)
        let box = try XCTUnwrap(document.page(at: 0)).bounds(for: .mediaBox)
        XCTAssertEqual(box.width, 135 * 72 / 25.4, accuracy: 0.1)
        XCTAssertEqual(box.height, 210 * 72 / 25.4, accuracy: 0.1)
        let text = try XCTUnwrap(document.string)
        for passage in ["ERIKA MUSTER", "Gesetzt mit Zadur", "Fassung abcdef1", "Umschlag: Paul Beispiel", "»Wo ist der Wärter?«", "⁂", "Pegel: 4,20 Meter.", "Nachwort"] {
            XCTAssertTrue(text.contains(passage), passage)
        }
        XCTAssertFalse(text.contains("Gisela") || text.contains("Uhrzeit") || text.contains("Danksagung"))
        for right in ["Für Mia", "Das Meer gibt", "Ankunft", "Die Flut", "Nachwort"] {
            XCTAssertEqual(page(of: right, in: document).map { $0 % 2 }, 1, "\(right) is on a right-hand page")
        }
        XCTAssertEqual(page(of: "Für Mia", in: document), 3)
        XCTAssertEqual(document.page(at: 2)?.string?.contains("1"), false, "no number below a dedication")
        XCTAssertEqual(document.page(at: 3)?.string ?? "", "", "the page behind it is empty")
        XCTAssertEqual(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Der Leuchtturm")
        let outline = try XCTUnwrap(document.outlineRoot)
        XCTAssertEqual((0..<outline.numberOfChildren).compactMap { outline.child(at: $0)?.label }, ["Ankunft", "Die Flut & das Meer", "Nachwort"])
        XCTAssertEqual(outline.child(at: 1)?.destination?.page.map { document.index(for: $0) + 1 }, page(of: "Die Flut", in: document))
        let links = (0..<document.pageCount).flatMap { document.page(at: $0)?.annotations ?? [] }.compactMap(\.url?.absoluteString)
        XCTAssertTrue(links.contains("https://creativecommons.org/licenses/by-sa/4.0/deed.de"))
    }

    func testManuscriptPDF() throws {
        let document = try pdf(sample(parts: true), .pdfManuscript, sceneTitles: true)
        XCTAssertEqual(try XCTUnwrap(document.page(at: 0)).bounds(for: .mediaBox).width, 595.3, accuracy: 0.1)
        let first = try XCTUnwrap(document.page(at: 0)?.string)
        XCTAssertTrue(first.contains("ca. 1.234 Wörter") && first.contains("Der Leuchtturm") && first.contains("Fassung abcdef1"))
        for index in 1..<document.pageCount {
            let text = try XCTUnwrap(document.page(at: index)?.string)
            XCTAssertTrue(text.contains("Erika Muster · Der Leuchtturm · \(index)") && text.contains("Fassung abcdef1"), "page \(index): every page can be told")
        }
        XCTAssertTrue(document.string!.contains("Am Anleger"))
        XCTAssertNotEqual(page(of: "Ankunft", in: document), page(of: "Erster Teil", in: document))
        let outline = try XCTUnwrap(document.outlineRoot)
        XCTAssertEqual(outline.child(at: 0)?.child(at: 0)?.label, "Ankunft", "the chapter is under its part")
    }

    func testCoverInTheBookPDF() throws {
        try CoverTests.image(.png, at: temp.appendingPathComponent("cover.png"))
        let book = sample()
        var manifest = book.manifest
        manifest.cover = "cover.png"
        let with = try pdf(BookContent(manifest: manifest, folder: temp, readScene: book.readScene), .pdfBook, "mit")
        let without = try pdf(book, .pdfBook, "ohne")
        XCTAssertEqual(with.pageCount, without.pageCount + 2, "the cover and the blank back of it")
        XCTAssertEqual(page(of: "Ankunft", in: with), page(of: "Ankunft", in: without).map { $0 + 2 })
    }

    /// Text nobody wrote, long enough for pages.
    func longText(paragraphs: Int) -> String {
        let sentences = ["Der Wind kam von Westen und trug den Geruch von Tang über die Klippen.", "Niemand hatte ihr gesagt, wie still es hier oben war.",
                         "Die Leuchtturmwärterin stellte die Sturmlaterne auf das Fensterbrett und wartete.", "Unten schlugen die Wellen gegen die Hafenmauer.",
                         "Am Donnerstagnachmittag war das Versorgungsschiff ausgeblieben, zum dritten Mal in diesem Herbst.", "»Morgen«, sagte sie."]
        return (0..<paragraphs).map { p in (0...(p * 7 % 5)).map { sentences[(p * 5 + $0 * 3) % sentences.count] }.joined(separator: " ") }.joined(separator: "\n\n")
    }

    func testPagesAreWellSet() throws {
        let manifest = Manifest(title: "T", authors: ["A"], language: "de", structure: (1...3).map { .chapter(Chapter(id: "c\($0)", title: "Kapitel \($0)", sceneIDs: ["s", "t"])) })
        let scenes = ["s": SceneFile(id: "s", body: longText(paragraphs: 70)), "t": SceneFile(id: "t", body: "> " + longText(paragraphs: 3).replacingOccurrences(of: "\n\n", with: "\n>\n> ") + "\n\n" + longText(paragraphs: 41))]
        let source = content(manifest, scenes)
        for design in [PrintDesign.book, .manuscript] {
            let set = BookTypesetter(BookDocument(source, options: ExportOptions(format: .pdfBook), stamp: stamp()), design: design, cover: nil).set()
            let rows = set.pages.flatMap { $0.rows.map(\.row) }
            XCTAssertGreaterThan(set.pages.count, 20)
            for page in set.pages {
                XCTAssertLessThanOrEqual(page.rows.last?.baseline ?? 0, design.floor + 0.1, "nothing below the last line")
                for (line, x) in page.rows.flatMap(\.row.texts) {
                    XCTAssertGreaterThanOrEqual(x, -0.1)
                    XCTAssertLessThanOrEqual(x + LineBreaker.width(line), design.measure + 4.5, "nothing beyond the edge but a comma or a hyphen")
                }
            }
            // No page ends with a line that belongs to the next one.
            for (page, next) in zip(set.pages, set.pages.dropFirst()) where !next.rows.isEmpty && page.rows.count > 5 && next.number != nil && next.head != nil {
                XCTAssertFalse(page.rows.last!.row.keepsNext)
            }
            guard design.isBook else { continue }
            let hyphens = rows.filter(\.endsInHyphen).count
            XCTAssertLessThan(Double(hyphens) / Double(rows.count), 0.25, "with words this long")
            XCTAssertTrue(zip(rows, rows.dropFirst()).filter { $0.endsInHyphen && $1.endsInHyphen }.count <= rows.count / 100)
            let stretched = rows.map(\.stretch).sorted()
            XCTAssertLessThan(stretched[rows.count * 95 / 100], 1, "spaces are seldom twice as wide")
            XCTAssertGreaterThanOrEqual(stretched[0], -0.34)
        }
    }

    func testLinesHoldAllTheText() {
        let font = CTFontCreateWithName("IowanOldStyle-Roman" as CFString, 10.5, nil)
        func lines(_ text: String, _ alignment: LineBreaker.Alignment, width: CGFloat = 280, balanced: Bool = false) -> [String] {
            let attributed = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
            return LineBreaker(language: "de").lines(attributed, width: width, indent: 11, alignment: alignment, balanced: balanced).map { line in
                let range = CTLineGetStringRange(line.text)
                return "\(range.length)" + (line.endsInHyphen ? "-" : "")
            }
        }
        let text = longText(paragraphs: 4).replacingOccurrences(of: "\n\n", with: " ")
        for alignment in [LineBreaker.Alignment.justified, .left, .centred, .right] {
            let set = lines(text, alignment)
            let characters = set.reduce(0) { $0 + Int($1.replacingOccurrences(of: "-", with: ""))! - ($1.hasSuffix("-") ? 1 : 0) }
            let spaces = set.dropLast().filter { !$0.hasSuffix("-") }.count
            XCTAssertEqual(characters + spaces, text.utf16.count, "every character but the spaces at the line ends")
        }
        // A word longer than the line, a script without spaces, an emoji at the edge: divided, not lost.
        XCTAssertGreaterThan(lines(String(repeating: "x", count: 200), .justified).count, 2)
        XCTAssertGreaterThan(lines(String(repeating: "漢字", count: 60), .left).count, 2)
        XCTAssertGreaterThan(lines(String(repeating: "👩‍👩‍👧", count: 60), .justified).count, 2)
        XCTAssertEqual(lines("", .justified), [])
        XCTAssertEqual(lines("Ein\nzwei", .justified).count, 2)
        XCTAssertEqual(lines("Der Leuchtturm am Ende der ganzen Welt", .centred, width: 190, balanced: true).count, lines("Der Leuchtturm am Ende der ganzen Welt", .centred, width: 190).count)
    }

    func testUnusualMarkupInEveryFormat() throws {
        let manifest = Manifest(title: "Markup <1>", authors: [], language: "xx", structure: [.chapter(Chapter(id: "c", title: "", sceneIDs: ["s", "fehlt"]))])
        let body = "Ein Satz.[<!-- [^1] -->]()\n\n[^1]: [^2]\n\n![Bild](fehlt.png)\n\n~~weg~~ `a<b` \u{1}\n\n- \n\n1. x\n\n   > y\n\n```\ncode\n```\n\n# K\n\n***\n\n\n***\n"
        for format in BookExport.formats {
            let file = try export(content(manifest, ["s": SceneFile(id: "s", body: body)]), ExportOptions(format: format))
            XCTAssertGreaterThan(try Data(contentsOf: file).count, 100, format.rawValue)
            if format == .epub { XCTAssertNoThrow(try XMLDocument(xmlString: try part(file, "EPUB/text/ch001.xhtml"))) }
            if format == .docx { XCTAssertNoThrow(try XMLDocument(xmlString: try part(file, "word/document.xml"))) }
        }
        XCTAssertThrowsError(try export(sample(), ExportOptions(format: .odt)))
        // An empty book is a title page.
        XCTAssertEqual(try pdf(content(Manifest(title: "Leer", authors: [], language: "de"), [:]), .pdfBook, "leer").pageCount, 2)
    }

    func testSceneTitlesDoNotBeginPages() throws {
        let plain = try pdf(sample(), .pdfBook, "ohne"), titled = try pdf(sample(), .pdfBook, "mit", sceneTitles: true)
        XCTAssertEqual(plain.pageCount, titled.pageCount)
        XCTAssertTrue(titled.string!.contains("AM ANLEGER"))
        var options = ExportOptions(format: .pdfBook)
        options.sceneTitles = true
        XCTAssertTrue(CombinedMarkdown.build(sample(), options: options, stamp: stamp()).contains("\n### Am Anleger {.unnumbered .scene-title}"), "on the Mac too")
    }

    // MARK: By hand

    /// With ZADUR_VISUAL_OUT set: the sample book of `VisualExportCheck` in every format, and how
    /// long a whole novel takes.
    func testWriteSamples() throws {
        guard let out = ProcessInfo.processInfo.environment["ZADUR_VISUAL_OUT"] else { throw XCTSkip("set ZADUR_VISUAL_OUT") }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("editor/public/samples/szene.md"), encoding: .utf8)
        var manifest = Manifest(title: "Der Leuchtturm am Ende der Welt", authors: ["Erika Muster"], language: "de",
                                structure: [.chapter(Chapter(id: "a", title: "Die Ankunft", sceneIDs: ["s1", "s2"])), .chapter(Chapter(id: "b", title: "Die Flut", sceneIDs: ["s3"]))])
        manifest.front = [BookPage(.dedication, sceneID: "w"), BookPage(.epigraph, sceneID: "m")]
        manifest.back = [BookPage(.afterword, sceneID: "n")]
        manifest.license = "CC-BY-SA-4.0"
        manifest.rights = "© 2026 Erika Muster\nUmschlagbild: Paul Beispiel"
        let note = "Auf dem Tisch lag ein Zettel, in der Schrift ihres Vaters:\n\n> Bin beim Boot. Wenn das Gewitter kommt, schließ die Läden.\n>\n> *Und vergiss den Schlüssel nicht.*\n\n"
        let book = content(manifest, [
            "s1": SceneFile(id: "s1", body: text, title: "Am Steg"), "s2": SceneFile(id: "s2", body: note + text), "s3": SceneFile(id: "s3", body: text + "\n\n- Laterne\n- Öl und ~~Dochte~~ Streichhölzer\n\n1. warten\n2. *wach* bleiben\n"),
            "w": SceneFile(id: "w", body: "Für Mia, die den Leuchtturm kannte."),
            "m": SceneFile(id: "m", body: "Das Meer gibt nichts zurück, \\\nes nimmt nur.\n\n– Sprichwort von der Küste"),
            "n": SceneFile(id: "n", body: "Den Leuchtturm am Ende der Welt gibt es nicht. Die Insel auch nicht; aber das Wetter."),
        ])
        for format in BookExport.formats {
            var options = ExportOptions(format: format)
            options.commentsAsAnnotations = true
            try BookExport.write(book, options: options, stamp: ExportStamp(commit: "42951edabc", date: Date(), versionName: "Hauptfassung", words: 1556),
                                 to: URL(fileURLWithPath: out).appendingPathComponent("eigen-\(format.rawValue).\(format.fileExtension)"))
        }
        let chapters = (0..<40).map { Chapter(id: "c\($0)", title: "Kapitel \($0 + 1)", sceneIDs: ["s1", "s2", "s3", "s1", "s2"]) }
        let novel = content(Manifest(title: "Roman", authors: ["E"], language: "de", structure: chapters.map { .chapter($0) }), ["s1": SceneFile(id: "s1", body: text), "s2": SceneFile(id: "s2", body: text), "s3": SceneFile(id: "s3", body: text)])
        for format in BookExport.formats {
            let start = Date(), file = URL(fileURLWithPath: out).appendingPathComponent("roman.\(format.rawValue)")
            try BookExport.write(novel, options: ExportOptions(format: format), stamp: stamp(), to: file)
            print("novel of \(TextStats.words(in: text) * 200) words, \(format.rawValue): \(String(format: "%.2f", Date().timeIntervalSince(start))) s, \(try Data(contentsOf: file).count / 1024) KB, \(PDFDocument(url: file)?.pageCount ?? 0) pages")
        }
        let set = BookTypesetter(BookDocument(book, options: ExportOptions(format: .pdfBook), stamp: stamp()), design: .book, cover: nil).set()
        for (number, page) in set.pages.enumerated() {
            for (index, row) in page.rows.enumerated() where row.row.stretch > 0.55 { print("wide: page \(number + 1), line \(index + 1), \(String(format: "%.2f", row.row.stretch))") }
        }
    }
}
