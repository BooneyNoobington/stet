import Foundation

/// A Word document in the styles of Zadur's template (`reference.docx`), as the Mac makes it
/// with Pandoc: title, imprint, book pages, headings Word's navigation knows, and comments as
/// Word's comments if the writer wants them.
struct WordWriter {
    private let book: BookDocument
    /// The addresses of links, in the order of their relations.
    private final class Links { var urls: [URL] = [] }
    private final class Lists { var starts: [Int?] = [] }
    private final class Marks { var used: Set<Int> = [] }
    private let links = Links(), lists = Lists(), marks = Marks()

    init(_ document: BookDocument) { book = document }

    private static let namespaces = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    """

    /// A4, as in the template.
    private let page = "<w:pgSz w:w=\"11906\" w:h=\"16838\" /><w:pgMar w:top=\"1417\" w:right=\"1417\" w:bottom=\"1417\" w:left=\"1417\" w:header=\"708\" w:footer=\"708\" w:gutter=\"0\" />"

    func write(to file: URL) throws {
        guard let template = ExportTemplate.url("reference.docx") else { throw BookExport.Problem.missingTemplate("reference.docx") }
        let reader = try ZipArchive.Reader(template)
        let document = document()  // first: it collects the links, lists and comments
        let replaced: [String: String] = [
            "word/document.xml": document,
            "word/comments.xml": comments(),
            "word/numbering.xml": numbering(),
            "docProps/core.xml": properties(),
            "docProps/app.xml": XMLText.declaration + "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>Zadur</Application></Properties>",
        ]
        let zip = try ZipWriter(creating: file)
        for entry in reader.entries where !entry.name.hasSuffix("/") {
            let data: Data
            if let text = replaced[entry.name] {
                data = Data(text.utf8)
            } else {
                guard let original = try reader.contents(of: entry.name, atMost: 4 << 20) else { continue }
                switch entry.name {
                case "word/styles.xml": data = Data(styles(String(decoding: original, as: UTF8.self)).utf8)
                case "word/_rels/document.xml.rels": data = Data(relations(String(decoding: original, as: UTF8.self)).utf8)
                default: data = original
                }
            }
            try zip.add(entry.name, data, date: book.stamp.date)
        }
        try zip.close()
    }

    // MARK: The text

    private func document() -> String {
        var body = ""
        body += paragraph("Title", [.text(book.manifest.title)])
        for author in book.manifest.authors where !author.isEmpty { body += paragraph("Author", [.text(author)]) }
        body += paragraph("Date", [.text(book.stamp.line)])
        body += paragraph("Impressum", Array(book.rights.map { [BookDocument.Inline.text($0)] }.joined(separator: [.lineBreak])))
        body += paragraph("Impressum", book.license)

        var startsPage = false  // after a page of its own
        for section in book.sections {
            let outline = section.outline
            if let heading = outline.heading {
                body += paragraph("Heading\(outline.level)", [.text(heading)], onNewPage: startsPage)
                startsPage = false
                body += blocks(section.blocks, headingLevel: outline.level + 1)
            } else if case .page(let kind) = outline.role {
                let style = kind == .epigraph ? "Motto" : kind == .dedication ? "Widmung" : "Seite"
                body += blocks(section.blocks, headingLevel: 2, style: style, onNewPage: true)
                startsPage = true
            }
        }
        return XMLText.declaration + """
        <w:document \(Self.namespaces)><w:body>
        \(body)<w:sectPr><w:footnotePr><w:numRestart w:val="eachSect" /></w:footnotePr>\(page)</w:sectPr>
        </w:body></w:document>
        """
    }

    /// `style`: for all paragraphs of a page of its own; nil: the first without indent, the rest with one.
    private func blocks(_ blocks: [BookDocument.Block], headingLevel: Int, style: String? = nil, onNewPage: Bool = false) -> String {
        var result = "", isFirst = true, startsPage = onNewPage
        func append(_ style: String, _ inlines: [BookDocument.Inline], _ extra: String = "") {
            result += paragraph(style, inlines, extra, onNewPage: startsPage)
            startsPage = false
        }
        func list(_ first: Int?, _ items: [[BookDocument.Block]], level: Int) {
            lists.starts.append(first)
            let number = lists.starts.count
            for item in items {
                for (index, block) in item.enumerated() {
                    switch block {
                    case .list(let first, let items):
                        list(first, items, level: min(level + 1, 8))
                    case .paragraph(let inlines):
                        append("Compact", inlines, index == 0 ? "<w:numPr><w:ilvl w:val=\"\(level)\" /><w:numId w:val=\"\(number)\" /></w:numPr>"
                            : "<w:ind w:left=\"\(720 * (level + 1))\" w:firstLine=\"0\" />")
                    default:
                        add(block)
                    }
                }
            }
        }
        func add(_ block: BookDocument.Block, quoted: Bool = false) {
            switch block {
            case .paragraph(let inlines):
                append(quoted ? "BlockText" : style ?? (isFirst ? "FirstParagraph" : "BodyText"), inlines)
                isFirst = false
            case .quote(let inner):
                for block in inner { add(block, quoted: true) }
                isFirst = true
            case .list(let first, let items):
                list(first, items, level: 0)
                isFirst = true
            case .heading(let inlines):
                append("Heading\(headingLevel)", inlines)
                isFirst = true
            case .sceneBreak:
                append("Szenenwechsel", [.text("#")])
                isFirst = true
            case .code(let text):
                let lines = text.components(separatedBy: "\n").map { [BookDocument.Inline.text($0, .code)] }
                append("FirstParagraph", Array(lines.joined(separator: [.lineBreak])))
                isFirst = true
            }
        }
        for block in blocks { add(block) }
        return result
    }

    private func paragraph(_ style: String, _ inlines: [BookDocument.Inline], _ extra: String = "", onNewPage: Bool = false) -> String {
        // The order of a paragraph's properties is fixed: style, page break, numbering, indent.
        "<w:p><w:pPr><w:pStyle w:val=\"\(style)\" />\(onNewPage ? "<w:pageBreakBefore />" : "")\(extra)</w:pPr>\(runs(inlines))</w:p>\n"
    }

    private func runs(_ inlines: [BookDocument.Inline]) -> String {
        var result = "", open: [Int] = []
        func end(_ number: Int) {
            guard let index = open.firstIndex(of: number) else { return }
            open.remove(at: index)
            result += "<w:commentRangeEnd w:id=\"\(number)\" /><w:r><w:rPr><w:rStyle w:val=\"CommentReference\" /></w:rPr><w:commentReference w:id=\"\(number)\" /></w:r>"
        }
        for inline in inlines {
            switch inline {
            case .lineBreak:
                result += "<w:r><w:br /></w:r>"
            case .commentStart(let number):
                guard book.comments.indices.contains(number), marks.used.insert(number).inserted else { continue }
                open.append(number)
                result += "<w:commentRangeStart w:id=\"\(number)\" />"
            case .commentEnd(let number):
                end(number)
            case .text(let text, let style, let link):
                var properties = ""
                if link != nil { properties += "<w:rStyle w:val=\"Hyperlink\" />" } else if style.contains(.code) { properties += "<w:rStyle w:val=\"VerbatimChar\" />" }
                if style.contains(.bold) { properties += "<w:b /><w:bCs />" }
                if style.contains(.italic) { properties += "<w:i /><w:iCs />" }
                if style.contains(.strike) { properties += "<w:strike />" }
                let run = "<w:r>\(properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>")<w:t xml:space=\"preserve\">\(XMLText.escape(text))</w:t></w:r>"
                if let link {
                    links.urls.append(link)
                    result += "<w:hyperlink r:id=\"rIdLink\(links.urls.count)\">\(run)</w:hyperlink>"
                } else {
                    result += run
                }
            }
        }
        for number in open { end(number) }
        return result
    }

    // MARK: The other parts

    private func comments() -> String {
        let date = XMLText.date(book.stamp.date)
        let all = marks.used.sorted().map { number in
            let comment = book.comments[number]
            let initials = String(comment.author.split(separator: " ").compactMap(\.first).prefix(3))
            return """
            <w:comment w:id="\(number)" w:author="\(XMLText.escape(comment.author))" w:date="\(date)" w:initials="\(XMLText.escape(initials))"><w:p><w:pPr><w:pStyle w:val="CommentText" /></w:pPr><w:r><w:rPr><w:rStyle w:val="CommentReference" /></w:rPr><w:annotationRef /></w:r><w:r><w:t xml:space="preserve">\(XMLText.escape(comment.text))</w:t></w:r></w:p></w:comment>

            """
        }.joined()
        return XMLText.declaration + "<w:comments \(Self.namespaces)>\n\(all)</w:comments>"
    }

    /// Bullets and numbers, each list with a count of its own.
    private func numbering() -> String {
        func levels(_ format: String, _ text: (Int) -> String) -> String {
            (0..<9).map { level in
                "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\" /><w:numFmt w:val=\"\(format)\" /><w:lvlText w:val=\"\(text(level))\" /><w:lvlJc w:val=\"left\" />"
                    + "<w:pPr><w:ind w:left=\"\(720 * (level + 1))\" w:hanging=\"360\" /></w:pPr></w:lvl>"
            }.joined()
        }
        let bullets = "<w:abstractNum w:abstractNumId=\"1\"><w:multiLevelType w:val=\"multilevel\" />\(levels("bullet") { $0 % 2 == 0 ? "•" : "–" })</w:abstractNum>"
        let numbers = "<w:abstractNum w:abstractNumId=\"2\"><w:multiLevelType w:val=\"multilevel\" />\(levels("decimal") { "%\($0 + 1)." })</w:abstractNum>"
        let all = lists.starts.enumerated().map { index, start in
            guard let start else { return "<w:num w:numId=\"\(index + 1)\"><w:abstractNumId w:val=\"1\" /></w:num>" }
            let overrides = (0..<9).map { "<w:lvlOverride w:ilvl=\"\($0)\"><w:startOverride w:val=\"\(start)\" /></w:lvlOverride>" }.joined()
            return "<w:num w:numId=\"\(index + 1)\"><w:abstractNumId w:val=\"2\" />\(overrides)</w:num>"
        }.joined()
        return XMLText.declaration + "<w:numbering \(Self.namespaces)>\(bullets)\(numbers)\(all)</w:numbering>"
    }

    /// The template's styles with the book's language (for Word's spelling check), and Word's own
    /// for comments, which the template doesn't have.
    private func styles(_ template: String) -> String {
        let language = book.manifest.language.contains("-") ? book.manifest.language
            : ["de": "de-DE", "en": "en-US", "fr": "fr-FR", "es": "es-ES", "it": "it-IT"][book.manifest.language.lowercased()] ?? book.manifest.language
        var result = template.replacingOccurrences(of: #"<w:lang w:val="[^"]*""#, with: "<w:lang w:val=\"\(XMLText.escape(language))\"", options: .regularExpression)
        func add(_ id: String, _ definition: String) {
            guard !result.contains("w:styleId=\"\(id)\""), let end = result.range(of: "</w:styles>", options: .backwards) else { return }
            result.insert(contentsOf: definition + "\n", at: end.lowerBound)
        }
        add("CommentText", "<w:style w:type=\"paragraph\" w:styleId=\"CommentText\"><w:name w:val=\"annotation text\" /><w:basedOn w:val=\"Normal\" /><w:rPr><w:sz w:val=\"20\" /><w:szCs w:val=\"20\" /></w:rPr></w:style>")
        add("CommentReference", "<w:style w:type=\"character\" w:styleId=\"CommentReference\"><w:name w:val=\"annotation reference\" /><w:rPr><w:sz w:val=\"16\" /><w:szCs w:val=\"16\" /></w:rPr></w:style>")
        return result
    }

    private func relations(_ template: String) -> String {
        let own = links.urls.enumerated().map { index, url in
            "<Relationship Id=\"rIdLink\(index + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"\(XMLText.escape(url.absoluteString))\" TargetMode=\"External\" />"
        }.joined()
        // The template's own link is only there to show its style.
        return template.replacingOccurrences(of: #"<Relationship [^>]*relationships/hyperlink"[^>]*/>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "</Relationships>", with: own + "</Relationships>")
    }

    private func properties() -> String {
        let date = XMLText.date(book.stamp.date)
        return XMLText.declaration + """
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\(XMLText.escape(book.manifest.title))</dc:title><dc:creator>\(XMLText.escape(book.author))</dc:creator><dc:description>\(XMLText.escape(book.stamp.line))</dc:description><dc:language>\(XMLText.escape(book.manifest.language))</dc:language><dcterms:created xsi:type="dcterms:W3CDTF">\(date)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(date)</dcterms:modified></cp:coreProperties>
        """
    }
}
