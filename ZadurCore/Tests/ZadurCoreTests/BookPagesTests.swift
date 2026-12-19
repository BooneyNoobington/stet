import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// Licence, copyright statement and book pages (Crea §3.3, §3.4): read, written, merged, exported.
extension ExportTests {
    func testRightsAndPagesInManifest() throws {
        let yaml = """
        format: 1
        title: "Der Leuchtturm"
        authors: ["Erika Muster"]
        language: de
        license: CC-BY-SA-4.0
        rights: |
          © 2026 Erika Muster
          Umschlagbild: Paul Beispiel
        front:
        - page: dedication
          scene: w1dm3t
        - page: frontispiz
          scene: f2rnt5
        - page: foreword
          scene: k3v9qa
        structure:
        - chapter: "Ankunft"
          id: c1abcde
          scenes: [k3v9qa, x4n2rb]
        back:
        - page: afterword
          scene: n4chw0
        - page: page
          scene: w1dm3t
        """
        let manifest = try Manifest.parse(yaml)
        XCTAssertEqual(manifest.license, "CC-BY-SA-4.0")
        XCTAssertEqual(manifest.rights, "© 2026 Erika Muster\nUmschlagbild: Paul Beispiel\n")
        XCTAssertEqual(manifest.front.map(\.sceneID), ["w1dm3t", "f2rnt5"], "a scene in a chapter is no book page")
        XCTAssertEqual(manifest.front[1].kind, "frontispiz", "an unknown kind is kept")
        XCTAssertEqual(manifest.front[1].pageKind, .page, "… and read as a page")
        XCTAssertEqual(manifest.back.map(\.sceneID), ["n4chw0"], "a scene is in front or at the back, not both")
        XCTAssertTrue(manifest.unknown.isEmpty)

        let written = manifest.yaml()
        XCTAssertTrue(written.contains("license: CC-BY-SA-4.0\nrights: |"), written)
        XCTAssertTrue(written.contains("front:\n- page: dedication\n  scene: w1dm3t\n- page: frontispiz\n"))
        let front = try XCTUnwrap(written.range(of: "front:")), structure = try XCTUnwrap(written.range(of: "structure:")), back = try XCTUnwrap(written.range(of: "back:"))
        XCTAssertTrue(front.lowerBound < structure.lowerBound && structure.lowerBound < back.lowerBound, "front, structure, back")
        XCTAssertEqual(try Manifest.parse(written), manifest)

        var plain = manifest
        plain.license = nil
        plain.rights = nil
        plain.front = []
        plain.back = []
        let bare = plain.yaml()
        XCTAssertFalse(bare.contains("license") || bare.contains("rights") || bare.contains("front") || bare.contains("back:"), "nothing new in a book without them")
    }

    func testAddingMovingAndDeletingPages() async throws {
        let book = try await Book.create(at: temp.appendingPathComponent("Seiten.crea"), title: "Der Leuchtturm", author: "Erika Muster")
        let afterword = try book.addPage(.afterword)
        let dedication = try book.addPage(.dedication)
        let foreword = try book.addPage(.foreword)
        let epigraph = try book.addPage(.epigraph)
        XCTAssertEqual(book.manifest.front.map(\.sceneID), [dedication.id, epigraph.id, foreword.id], "in the usual order")
        XCTAssertEqual(book.manifest.back.map(\.sceneID), [afterword.id])
        XCTAssertEqual(try book.readScene(dedication.id).title, "Widmung")
        XCTAssertEqual(try book.readScene(afterword.id).title, "Nachwort")
        XCTAssertEqual(book.unplacedSceneIDs(), [], "pages aren't unplaced scenes")

        try book.updateManifest { $0.movePage(foreword.id, by: 1) }
        XCTAssertEqual(book.manifest.back.map(\.sceneID), [foreword.id, afterword.id], "down from the front's end: behind the story")
        try book.updateManifest { $0.movePage(foreword.id, by: -1) }
        XCTAssertEqual(book.manifest.front.last?.sceneID, foreword.id, "and back")
        try book.updateManifest { $0.setPageKind(.page, of: foreword.id) }
        XCTAssertEqual(book.manifest.page(foreword.id)?.pageKind, .page)

        // Into a chapter: a scene of the story then.
        let chapter = book.manifest.chapters[0].id
        try book.updateManifest { $0.moveScene(epigraph.id, toChapter: chapter, at: .max) }
        XCTAssertFalse(book.manifest.pageSceneIDs.contains(epigraph.id))
        XCTAssertTrue(book.manifest.sceneIDs.contains(epigraph.id))

        try book.deleteScene(dedication.id)
        XCTAssertFalse(book.manifest.pageSceneIDs.contains(dedication.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: book.sceneURL(dedication.id).path))

        // Pages don't count as the book's words.
        var page = try book.readScene(afterword.id)
        page.body = "Dieses Nachwort hat sieben Wörter, nicht mehr."
        try book.writeScene(page)
        XCTAssertEqual(book.totalWords(), 0)
    }

    /// A dedication rewritten in an experiment and adopted on its own stays the dedication, and a
    /// page only the experiment has comes over as a page (they went into the last chapter once).
    func testAdoptingAPageKeepsItAPage() async throws {
        let book = try await Book.create(at: temp.appendingPathComponent("Seiten.crea"), title: "Der Leuchtturm", author: "Erika Muster")
        let dedication = try book.addPage(.dedication)
        _ = try await book.saveVersion()
        let branch = try await book.startExperiment(named: "Anderer Anfang", carryChanges: false)
        var page = try book.readScene(dedication.id)
        page.body = "Für Lene\n"
        try book.writeScene(page)
        let foreword = try book.addPage(.foreword)
        // Not where a foreword usually goes: the experiment's place counts.
        try book.updateManifest { $0.movePage(foreword.id, by: 1) }
        _ = try await book.saveVersion()

        _ = try await book.adoptScenes([dedication.id, foreword.id], from: branch)
        XCTAssertEqual(book.manifest.front.map(\.sceneID), [dedication.id])
        XCTAssertEqual(book.manifest.back.map(\.sceneID), [foreword.id])
        XCTAssertEqual(book.manifest.sceneIDs.count, 1, "nothing new in the story")
        XCTAssertEqual(try book.readScene(dedication.id).body, "Für Lene\n")
        XCTAssertEqual(book.manifest.textIDs, [dedication.id, book.manifest.sceneIDs[0], foreword.id])
        XCTAssertTrue(book.manifest.hasText(foreword.id) && !book.manifest.hasText("xyz"))
    }

    func testQuoteConversionCounts() {
        let texts = ["»Ja«, sagte sie.\n", "\"Ja\", sagte sie. 'Nein.'\n", "Nichts.\n"]
        let offer = QuoteConversion(style: .guillemets, texts: texts, afterChange: true)
        XCTAssertEqual(offer?.marks, 4)
        XCTAssertEqual(offer?.scenes, 1)
        XCTAssertEqual(QuoteConversion.converted(texts[1], to: .guillemets).text, "»Ja«, sagte sie. ›Nein.‹\n")
        XCTAssertNil(QuoteConversion(style: .guillemets, texts: [texts[0]], afterChange: false))
        XCTAssertEqual(Manifest.list(" Erika Muster, Paul Beispiel ,, "), ["Erika Muster", "Paul Beispiel"])
    }

    func testMergingRightsAndPages() throws {
        let base = try Manifest.parse("""
        format: 1
        title: T
        authors: [A]
        language: de
        front:
        - page: foreword
          scene: vorw01
        structure:
        - chapter: K
          id: c1abcde
          scenes: [s1]
        """)
        var ours = base
        ours.insertPage(BookPage(.dedication, sceneID: "widm01"))
        ours.setPageKind(.page, of: "vorw01")
        var theirs = base
        theirs.license = "CC-BY-4.0"
        theirs.insertPage(BookPage(.afterword, sceneID: "nach01"))
        theirs.setPageKind(.epigraph, of: "vorw01")
        let merged = Manifest.merge(base: base, ours: ours, theirs: theirs)
        XCTAssertEqual(merged.license, "CC-BY-4.0")
        XCTAssertEqual(merged.front.map(\.sceneID), ["widm01", "vorw01"])
        XCTAssertEqual(merged.back.map(\.sceneID), ["nach01"])
        XCTAssertEqual(merged.page("vorw01")?.pageKind, .page, "both changed the kind: the main version's")

        // A page one side moved into a chapter stays there only.
        var moved = base
        moved.moveScene("vorw01", toChapter: "c1abcde", at: .max)
        let again = Manifest.merge(base: base, ours: moved, theirs: theirs)
        XCTAssertTrue(again.sceneIDs.contains("vorw01"))
        XCTAssertFalse(again.pageSceneIDs.contains("vorw01"))
    }

    func testRightsStatements() throws {
        var manifest = Manifest(title: "T", authors: ["Erika Muster", "Paul Beispiel"], language: "de")
        XCTAssertEqual(manifest.rightsStatement(fallbackYear: 2027), "© 2027 Erika Muster, Paul Beispiel")
        manifest.year = 2026
        XCTAssertEqual(manifest.rightsStatement(fallbackYear: 2027), "© 2026 Erika Muster, Paul Beispiel")
        manifest.rights = "  Text © Erika Muster  \n"
        XCTAssertEqual(manifest.rightsStatement(fallbackYear: 2027), "Text © Erika Muster")

        XCTAssertEqual(BookLicense.statement(nil, language: "de"), "Alle Rechte vorbehalten.")
        XCTAssertEqual(BookLicense.statement(nil, language: "en-GB"), "All rights reserved.")
        XCTAssertEqual(BookLicense.statement("CC-BY-SA-4.0", language: "de"),
                       "Lizenz: CC BY-SA 4.0 (Namensnennung, Weitergabe unter gleichen Bedingungen): <https://creativecommons.org/licenses/by-sa/4.0/deed.de>")
        XCTAssertEqual(BookLicense.statement("cc0-1.0", language: "en", link: false),
                       "Dedicated to the public domain under CC0 1.0: https://creativecommons.org/publicdomain/zero/1.0/")
        XCTAssertEqual(BookLicense.statement("MIT OR Apache-2.0", language: "de"), "Lizenz: MIT OR Apache-2.0")
        XCTAssertEqual(BookLicense.label("CC-BY-NC-ND-4.0"), "CC BY-NC-ND 4.0")
        XCTAssertEqual(BookLicense.label(nil), "Alle Rechte vorbehalten")
    }

    /// The export book with a dedication, a motto, an afterword, an empty acknowledgements page,
    /// a licence and a statement over two lines.
    func makeBookWithPages() async throws -> Book {
        let book = try await makeBook()
        func page(_ kind: PageKind, _ body: String) throws {
            var scene = try book.addPage(kind)
            scene.body = body
            try book.writeScene(scene)
        }
        try page(.dedication, "Für Mia, die den Leuchtturm kannte.\n")
        try page(.epigraph, "Das Meer gibt nichts zurück.\n\n– Sprichwort\n")
        try page(.afterword, "Den Leuchtturm gibt es nicht. {>>stimmt das?<<}\n")
        try page(.acknowledgements, "")
        try book.updateManifest {
            $0.license = "CC-BY-SA-4.0"
            $0.rights = "© 2026 Erika Muster\nUmschlag: Paul Beispiel"
        }
        try await book.saveVersion()
        return book
    }

    func testCombinedMarkdownWithPages() async throws {
        let book = try await makeBookWithPages()
        let typst = CombinedMarkdown.build(book.content, options: ExportOptions(format: .pdfBook), stamp: stamp())
        XCTAssertTrue(typst.contains(#"zadur-rights: "© 2026 Erika Muster\\\nUmschlag: Paul Beispiel""#), typst)
        XCTAssertTrue(typst.contains(#"zadur-license: "Lizenz: CC BY-SA 4.0 (Namensnennung, Weitergabe unter gleichen Bedingungen): <https://creativecommons.org/licenses/by-sa/4.0/deed.de>""#))
        let dedication = try XCTUnwrap(typst.range(of: "::: {.zadur-dedication title=\"Widmung\"}\n\nFür Mia, die den Leuchtturm kannte.\n\n:::"))
        let motto = try XCTUnwrap(typst.range(of: "::: {.zadur-epigraph title=\"Motto\"}\n\nDas Meer gibt nichts zurück.\n\n– Sprichwort\n\n:::"))
        let firstChapter = try XCTUnwrap(typst.range(of: "\n# Ankunft\n"))
        let lastScene = try XCTUnwrap(typst.range(of: "Tendenz steigend."))
        let afterword = try XCTUnwrap(typst.range(of: "# Nachwort {.unnumbered .zadur-page epub:type=afterword}\n\nDen Leuchtturm gibt es nicht."))
        XCTAssertTrue(dedication.lowerBound < motto.lowerBound && motto.lowerBound < firstChapter.lowerBound, "front pages before the story")
        XCTAssertTrue(lastScene.lowerBound < afterword.lowerBound, "the afterword after it")
        XCTAssertFalse(typst.contains("Danksagung"), "an empty page is left out")
        XCTAssertFalse(typst.contains("stimmt das"), "comments are gone from pages too")

        let epub = CombinedMarkdown.build(book.content, options: ExportOptions(format: .epub), stamp: stamp())
        XCTAssertTrue(epub.contains(#"rights: "© 2026 Erika Muster · Umschlag: Paul Beispiel · Lizenz: CC BY-SA 4.0 (Namensnennung, Weitergabe unter gleichen Bedingungen): https://creativecommons.org/licenses/by-sa/4.0/deed.de""#), "dc:rights, without Markdown")
        let colophon = try XCTUnwrap(epub.range(of: "# Über diese Ausgabe"))
        XCTAssertTrue(try XCTUnwrap(epub.range(of: "# Nachwort")).lowerBound < colophon.lowerBound)

        let word = CombinedMarkdown.build(book.content, options: ExportOptions(format: .docx), stamp: stamp())
        XCTAssertTrue(word.contains("::: {custom-style=\"Impressum\"}\n\n© 2026 Erika Muster\\\nUmschlag: Paul Beispiel\n\nLizenz: CC BY-SA 4.0"))

        let markdown = CombinedMarkdown.build(book.content, options: ExportOptions(format: .markdown), stamp: stamp())
        XCTAssertTrue(markdown.contains("# Nachwort {.unnumbered}\n"), "plain Markdown keeps it simple")
    }

    func testExportWithPages() async throws {
        try requireTools()
        let book = try await makeBookWithPages()
        let out = temp.appendingPathComponent("Ausgabe")

        let bookPDF = try await Exporter.export(book, options: ExportOptions(format: .pdfBook), to: out.appendingPathComponent("B.pdf"))
        let b = try pdfText(bookPDF.file)
        XCTAssertTrue(b.text.contains("Für Mia, die den Leuchtturm kannte."))
        XCTAssertTrue(b.text.contains("Das Meer gibt nichts zurück."))
        XCTAssertTrue(b.text.contains("Den Leuchtturm gibt es nicht."))
        XCTAssertTrue(b.text.contains("Umschlag: Paul Beispiel"))
        XCTAssertTrue(b.text.contains("CC BY-SA 4.0"))
        XCTAssertTrue(b.text.contains("creativecommons.org/licenses/by-sa/4.0/deed.de"))

        let manuscript = try pdfText(try await Exporter.export(book, options: ExportOptions(format: .pdfManuscript), to: out.appendingPathComponent("M.pdf")).file)
        XCTAssertTrue(manuscript.text.contains("Für Mia"))
        XCTAssertTrue(manuscript.text.contains("© 2026 Erika Muster"))

        let epub = try await Exporter.export(book, options: ExportOptions(format: .epub), to: out.appendingPathComponent("E.epub"))
        let opf = try await zipEntry(epub.file, "EPUB/content.opf")
        XCTAssertTrue(opf.contains("<dc:rights>© 2026 Erika Muster · Umschlag: Paul Beispiel · Lizenz: CC BY-SA 4.0"))
        let first = try await zipEntry(epub.file, "EPUB/text/ch001.xhtml")
        XCTAssertTrue(first.contains(#"epub:type="dedication""#), first)
        XCTAssertTrue(first.contains("zadur-hidden"))
        XCTAssertTrue(first.contains("Für Mia"))
        let nav = try await zipEntry(epub.file, "EPUB/nav.xhtml")
        XCTAssertFalse(nav.contains("Widmung") || nav.contains("Motto"), "no contents entry for a page without a heading")
        XCTAssertTrue(nav.contains("Nachwort"))
        let css = try await zipEntry(epub.file, "EPUB/styles/stylesheet1.css")
        XCTAssertTrue(css.contains("h1.zadur-hidden"))

        let docx = try await Exporter.export(book, options: ExportOptions(format: .docx), to: out.appendingPathComponent("W.docx"))
        let document = try await zipEntry(docx.file, "word/document.xml")
        XCTAssertTrue(document.contains("Für Mia"))
        XCTAssertTrue(document.contains(#"<w:br w:type="page""#), "the dedication on a page of its own")
        XCTAssertTrue(document.contains("Umschlag: Paul Beispiel"))
    }
}
