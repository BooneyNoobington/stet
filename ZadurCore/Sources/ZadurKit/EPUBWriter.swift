import CryptoKit
import Foundation

/// An e-book (EPUB 3): one file per chapter, contents, cover, the book's own stylesheet and an
/// imprint at the end. Built like the Mac's with Pandoc, with the same names and classes, so a
/// stylesheet written for one fits the other.
struct EPUBWriter {
    private let content: BookContent
    private let book: BookDocument

    init(_ content: BookContent, _ document: BookDocument) {
        self.content = content
        book = document
    }

    /// One XHTML file in EPUB/text.
    private struct Page {
        var name: String
        var title: String
        /// Level and part for the contents; nil: not in them (a dedication).
        var inContents: (level: Int, isInPart: Bool)?
        /// frontmatter, bodymatter or backmatter
        var matter: String
        var body: String
        var hasDrawing = false
    }

    func write(to file: URL) throws {
        var pages: [Page] = []
        var media: (name: String, type: String, data: Data)?
        if let cover = CoverFile.url(in: content.folder, manifest: book.manifest) {
            // Formats e-readers know stay as they are.
            let ext = cover.pathExtension.lowercased()
            let isPNG = ext == "png", isKnown = CoverFile.formats.contains(ext)
            let size = CoverFile.pixelSize(of: cover) ?? CGSize(width: 1600, height: 2400)
            media = ("cover." + (isPNG ? "png" : "jpg"), isPNG ? "image/png" : "image/jpeg",
                     try isKnown ? Data(contentsOf: cover) : CoverFile.jpeg(from: cover))
            pages.append(coverPage(image: media!.name, size: size))
        }
        pages.append(titlePage)
        pages += chapters
        pages.append(colophon)

        let zip = try ZipWriter(creating: file)
        // The type comes first and as it is: readers look for it at that place in the file.
        try zip.add("mimetype", Data("application/epub+zip".utf8), date: book.stamp.date, compress: false)
        func add(_ name: String, _ text: String) throws { try zip.add(name, Data(text.utf8), date: book.stamp.date) }
        try add("META-INF/container.xml", XMLText.declaration + """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="EPUB/content.opf" media-type="application/oebps-package+xml" />
          </rootfiles>
        </container>

        """)
        try add("EPUB/content.opf", package(pages, cover: media.map { ($0.name, $0.type) }))
        try add("EPUB/nav.xhtml", navigation(pages))
        try add("EPUB/toc.ncx", ncx(pages))
        try add("EPUB/styles/stylesheet1.css", stylesheet())
        for page in pages { try add("EPUB/text/" + page.name, xhtml(title: page.title, matter: page.matter, css: "../styles/stylesheet1.css", page.body)) }
        if let media { try zip.add("EPUB/media/" + media.name, media.data, date: book.stamp.date, compress: false) }
        try zip.close()
    }

    private func stylesheet() throws -> String {
        let own = book.manifest.epubCSS.flatMap { try? String(contentsOf: content.folder.appendingPathComponent($0), encoding: .utf8) }
        return (own.map { $0 + "\n" } ?? "") + String(decoding: try ExportTemplate.data("epub.css"), as: UTF8.self)
    }

    // MARK: Pages

    private func coverPage(image: String, size: CGSize) -> Page {
        let w = Int(size.width), h = Int(size.height)
        return Page(name: "cover.xhtml", title: "Cover", matter: "frontmatter", body: """
        <section epub:type="cover">
        <div id="cover-image">
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" version="1.1" width="100%" height="100%" viewBox="0 0 \(w) \(h)" preserveAspectRatio="xMidYMid" role="img" aria-label="\(XMLText.escape(book.manifest.title))">
        <image width="\(w)" height="\(h)" xlink:href="../media/\(image)" />
        </svg>
        </div>
        </section>
        """, hasDrawing: true)
    }

    private var titlePage: Page {
        let authors = book.manifest.authors.filter { !$0.isEmpty }.map { "  <p class=\"author\">\(XMLText.escape($0))</p>\n" }.joined()
        return Page(name: "title_page.xhtml", title: book.manifest.title, matter: "frontmatter", body: """
        <section epub:type="titlepage" class="titlepage">
          <h1 class="title">\(XMLText.escape(book.manifest.title))</h1>
        \(authors)  <div class="rights">\(XMLText.escape(rightsLine))</div>
        </section>
        """)
    }

    private var rightsLine: String {
        (book.rights + [BookLicense.statement(book.manifest.license, language: book.manifest.language, link: false)]).joined(separator: " · ")
    }

    private var chapters: [Page] {
        let structure = book.sections.indices.filter { if case .page = book.sections[$0].outline.role { false } else { true } }
        return book.sections.enumerated().map { index, section in
            let outline = section.outline
            var classes = ["level\(outline.level)"], type: String?, headingClasses: [String] = []
            switch outline.role {
            case .part:
                classes.append("part")
                headingClasses = ["part"]
                type = "part"
            case .chapter:
                type = "chapter"
            case .page(let kind):
                // A page without a heading has a hidden one: its file needs a name.
                headingClasses = outline.heading == nil ? ["zadur-hidden", "zadur-" + (kind.hasHeading ? "untitled" : kind.rawValue)] : ["zadur-page"]
                classes += headingClasses
                type = kind.epubType
            }
            let attributes = headingClasses.isEmpty ? "" : " class=\"\(headingClasses.joined(separator: " "))\""
            let body = """
            <section class="\(classes.joined(separator: " "))"\(type.map { " epub:type=\"\($0)\"" } ?? "")>
            <h\(outline.level)\(attributes)>\(XMLText.escape(outline.name))</h\(outline.level)>
            \(html(section.blocks))</section>
            """
            let matter = index < (structure.first ?? 0) ? "frontmatter" : index > (structure.last ?? .max) ? "backmatter" : "bodymatter"
            return Page(name: String(format: "ch%03d.xhtml", index + 1), title: outline.name,
                        inContents: outline.heading == nil ? nil : (outline.level, outline.isInPart), matter: matter, body: body)
        }
    }

    private var colophon: Page {
        let title = "Über diese Ausgabe"
        return Page(name: String(format: "ch%03d.xhtml", book.sections.count + 1), title: title, inContents: (1, false), matter: "backmatter", body: """
        <section class="level1 colophon" epub:type="colophon">
        <h1 class="colophon">\(title)</h1>
        <p>\(book.rights.map(XMLText.escape).joined(separator: "<br />\n"))</p>
        <p>\(html(book.license))</p>
        <p>\(XMLText.escape(book.stamp.line)). Gesetzt mit Zadur.</p>
        </section>
        """)
    }

    private func xhtml(title: String, matter: String, css: String, _ body: String) -> String {
        let language = XMLText.escape(book.manifest.language)
        return XMLText.declaration + """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="\(language)" xml:lang="\(language)">
        <head>
          <meta charset="utf-8" />
          <meta name="generator" content="Zadur" />
          <title>\(XMLText.escape(title))</title>
          <link rel="stylesheet" type="text/css" href="\(css)" />
        </head>
        <body epub:type="\(matter)">
        \(body)
        </body>
        </html>

        """
    }

    // MARK: Text

    private func html(_ blocks: [BookDocument.Block]) -> String { blocks.map(html).joined() }

    private func html(_ block: BookDocument.Block) -> String {
        switch block {
        case .paragraph(let inlines): return "<p>\(html(inlines))</p>\n"
        case .quote(let blocks): return "<blockquote>\n\(html(blocks))</blockquote>\n"
        case .heading(let inlines): return "<h3 class=\"scene-title\">\(html(inlines))</h3>\n"
        case .sceneBreak: return "<p class=\"scene-break\">⁂</p>\n"
        case .code(let text): return "<pre><code>\(XMLText.escape(text))</code></pre>\n"
        case .list(let first, let items):
            let tag = first == nil ? "ul" : "ol"
            let start = (first ?? 1) == 1 ? "" : " start=\"\(first!)\""
            let entries = items.map { item -> String in
                // A line of its own in the list needs no paragraph's indent.
                if case .paragraph(let inlines)? = item.first { return "<li>\(html(inlines))\(item.count > 1 ? "\n" + html(Array(item.dropFirst())) : "")</li>\n" }
                return "<li>\(html(item))</li>\n"
            }
            return "<\(tag)\(start)>\n\(entries.joined())</\(tag)>\n"
        }
    }

    private func html(_ inlines: [BookDocument.Inline]) -> String {
        inlines.map { inline in
            switch inline {
            case .lineBreak: return "<br />\n"
            case .commentStart, .commentEnd: return ""
            case .text(let text, let style, let link):
                var result = XMLText.escape(text)
                if style.contains(.code) { result = "<code>\(result)</code>" }
                if style.contains(.strike) { result = "<del>\(result)</del>" }
                if style.contains(.italic) { result = "<em>\(result)</em>" }
                if style.contains(.bold) { result = "<strong>\(result)</strong>" }
                if let link { result = "<a href=\"\(XMLText.escape(link.absoluteString))\">\(result)</a>" }
                return result
            }
        }.joined()
    }

    // MARK: The package

    /// The same version of a book is the same e-book, however often it's exported.
    private var identifier: String {
        var bytes = Array(SHA256.hash(data: Data((book.stamp.commit + "\n" + book.manifest.title).utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x80  // version 8: made by a rule of one's own
        bytes[8] = bytes[8] & 0x3F | 0x80
        let uuid = bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return "urn:uuid:" + UUID(uuid: uuid).uuidString.lowercased()
    }

    private func package(_ pages: [Page], cover: (name: String, type: String)?) -> String {
        let manifest = book.manifest, date = XMLText.date(book.stamp.date)
        func id(_ page: Page) -> String { page.name.replacingOccurrences(of: ".", with: "_") }
        let creators = manifest.authors.filter { !$0.isEmpty }.enumerated().map { index, name in
            """
                <dc:creator id="epub-creator-\(index + 1)">\(XMLText.escape(name))</dc:creator>
                <meta refines="#epub-creator-\(index + 1)" property="role" scheme="marc:relators">aut</meta>

            """
        }.joined()
        let items = pages.map { page in
            "    <item id=\"\(id(page))\" href=\"text/\(page.name)\" media-type=\"application/xhtml+xml\"\(page.hasDrawing ? " properties=\"svg\"" : "") />\n"
        }.joined()
        let spine = pages.flatMap { page in
            ["    <itemref idref=\"\(id(page))\" />\n"] + (page.name == "title_page.xhtml" ? ["    <itemref idref=\"nav\" />\n"] : [])
        }.joined()
        return XMLText.declaration + """
        <package version="3.0" xmlns="http://www.idpf.org/2007/opf" xml:lang="\(XMLText.escape(manifest.language))" unique-identifier="epub-id-1">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="epub-id-1">\(identifier)</dc:identifier>
            <dc:title id="epub-title-1">\(XMLText.escape(manifest.title))</dc:title>
            <dc:date id="epub-date">\(date)</dc:date>
            <dc:language>\(XMLText.escape(manifest.language))</dc:language>
        \(creators)    <dc:description>\(XMLText.escape(book.stamp.line))</dc:description>
            <dc:rights>\(XMLText.escape(rightsLine))</dc:rights>
            <meta property="dcterms:modified">\(date)</meta>
            <meta property="schema:accessMode">textual</meta>
            <meta property="schema:accessModeSufficient">textual</meta>
            <meta property="schema:accessibilityFeature">readingOrder</meta>
            <meta property="schema:accessibilityFeature">structuralNavigation</meta>
            <meta property="schema:accessibilityFeature">tableOfContents</meta>
            <meta property="schema:accessibilityHazard">none</meta>
        \(cover == nil ? "" : "    <meta name=\"cover\" content=\"cover-image\" />\n")  </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml" />
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav" />
            <item id="stylesheet1" href="styles/stylesheet1.css" media-type="text/css" />
        \(cover.map { "    <item id=\"cover-image\" href=\"media/\($0.name)\" media-type=\"\($0.type)\" properties=\"cover-image\" />\n" } ?? "")\(items)  </manifest>
          <spine toc="ncx">
        \(spine)  </spine>
        </package>

        """
    }

    /// The contents as a tree: a part's chapters are under it.
    private func contents(_ pages: [Page]) -> [(page: Page, inner: [Page])] {
        var result: [(page: Page, inner: [Page])] = []
        for page in pages {
            guard let place = page.inContents else { continue }
            if place.isInPart, !result.isEmpty { result[result.count - 1].inner.append(page) } else { result.append((page, [])) }
        }
        return result
    }

    private func navigation(_ pages: [Page]) -> String {
        let name = book.isGerman ? "Inhalt" : "Contents"
        func link(_ page: Page) -> String { "<a href=\"text/\(page.name)\">\(XMLText.escape(page.title))</a>" }
        let entries = contents(pages).map { entry in
            let inner = entry.inner.map { "<li>\(link($0))</li>\n" }.joined()
            return "<li>\(link(entry.page))\(inner.isEmpty ? "" : "\n<ol class=\"toc\">\n\(inner)</ol>\n")</li>\n"
        }.joined()
        let start = pages.first { $0.matter == "bodymatter" }.map { "<li><a href=\"text/\($0.name)\" epub:type=\"bodymatter\">\(XMLText.escape($0.title))</a></li>\n" } ?? ""
        let cover = pages.first { $0.hasDrawing }.map { "<li><a href=\"text/\($0.name)\" epub:type=\"cover\">Cover</a></li>\n" } ?? ""
        return xhtml(title: name, matter: "frontmatter", css: "styles/stylesheet1.css", """
        <nav epub:type="toc" role="doc-toc" id="toc">
        <h1 id="toc-title">\(name)</h1>
        <ol class="toc">
        \(entries)</ol>
        </nav>
        <nav epub:type="landmarks" id="landmarks" hidden="hidden">
        <ol>
        \(cover)<li><a href="text/title_page.xhtml" epub:type="titlepage">\(XMLText.escape(book.manifest.title))</a></li>
        <li><a href="#toc" epub:type="toc">\(name)</a></li>
        \(start)</ol>
        </nav>
        """)
    }

    /// The contents once more for older readers (EPUB 2).
    private func ncx(_ pages: [Page]) -> String {
        var count = 0
        func point(_ page: Page, _ inner: String = "") -> String {
            "<navPoint id=\"navPoint-\(count)\">\n<navLabel><text>\(XMLText.escape(page.title))</text></navLabel>\n<content src=\"text/\(page.name)\" />\n\(inner)</navPoint>\n"
        }
        var points = ""
        let entries = contents(pages)
        for entry in entries {
            var inner = ""
            for page in entry.inner {
                count += 1
                inner += point(page)
            }
            count += 1
            points += point(entry.page, inner)
        }
        return XMLText.declaration + """
        <ncx version="2005-1" xmlns="http://www.daisy.org/z3986/2005/ncx/">
        <head>
        <meta name="dtb:uid" content="\(identifier)" />
        <meta name="dtb:depth" content="\(entries.contains { !$0.inner.isEmpty } ? 2 : 1)" />
        <meta name="dtb:totalPageCount" content="0" />
        <meta name="dtb:maxPageNumber" content="0" />
        </head>
        <docTitle><text>\(XMLText.escape(book.manifest.title))</text></docTitle>
        <navMap>
        \(points)</navMap>
        </ncx>

        """
    }
}
