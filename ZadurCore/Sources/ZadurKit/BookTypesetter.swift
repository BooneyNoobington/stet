import CoreGraphics
import CoreText
import Foundation

/// The measures of a printed book or manuscript, in points: the same as the Mac's Typst templates
/// (`book.typ`, `manuscript.typ`).
struct PrintDesign {
    struct Fonts {
        var regular: String, italic: String, bold: String, boldItalic: String
    }

    var isBook: Bool
    var page: CGSize
    /// Margins; `inner` at the spine of a book.
    var inner: CGFloat, outer: CGFloat, top: CGFloat, bottom: CGFloat
    var fonts: Fonts
    var size: CGFloat
    /// From a line's top edge to its baseline, and from there to the next line's top, per point of size.
    var lineHeight: CGFloat, leading: CGFloat
    var indent: CGFloat, quoteIndent: CGFloat
    var quoteSize: CGFloat, quoteInset: CGFloat, quoteSpace: CGFloat
    var sceneBreak: String, sceneBreakGrey: CGFloat, sceneBreakSpace: CGFloat
    /// Where a chapter's heading begins, below the top margin; its size and the space after it, by level.
    var headingDrop: CGFloat
    var headings: [(size: CGFloat, space: CGFloat)]
    var sceneTitleSize: CGFloat, sceneTitleAbove: CGFloat, sceneTitleBelow: CGFloat

    static let mm: CGFloat = 72 / 25.4

    /// 13.5 × 21 cm, justified, running heads, chapters on right-hand pages.
    static let book = PrintDesign(
        isBook: true, page: CGSize(width: 135 * mm, height: 210 * mm), inner: 20 * mm, outer: 16 * mm, top: 21 * mm, bottom: 23 * mm,
        fonts: Fonts(regular: "IowanOldStyle-Roman", italic: "IowanOldStyle-Italic", bold: "IowanOldStyle-Bold", boldItalic: "IowanOldStyle-BoldItalic"),
        size: 10.5, lineHeight: 1.036, leading: 0.7, indent: 1.1 * 10.5, quoteIndent: 1.1 * 9.5,
        quoteSize: 9.5, quoteInset: 1.2 * 10.5, quoteSpace: 1.1 * 10.5,
        sceneBreak: "⁂", sceneBreakGrey: 60 / 255, sceneBreakSpace: 1.2 * 10.5,
        headingDrop: 0.24 * (210 - 21 - 23) * mm, headings: [(15, 38.2), (14, 30.2)],
        sceneTitleSize: 9.5, sceneTitleAbove: 1.4 * 10.5, sceneTitleBelow: 0.9 * 10.5
    )

    /// A4, Times 12 pt, ragged, wide lines, name and title on every page.
    static let manuscript = PrintDesign(
        isBook: false, page: CGSize(width: 210 * mm, height: 297 * mm), inner: 25 * mm, outer: 25 * mm, top: 30 * mm, bottom: 26 * mm,
        fonts: Fonts(regular: "TimesNewRomanPSMT", italic: "TimesNewRomanPS-ItalicMT", bold: "TimesNewRomanPS-BoldMT", boldItalic: "TimesNewRomanPS-BoldItalicMT"),
        size: 12, lineHeight: 0.662, leading: 1.15, indent: 12.5 * mm, quoteIndent: 6 * mm,
        quoteSize: 12, quoteInset: 12.5 * mm, quoteSpace: 2.1 * 12,
        sceneBreak: "#", sceneBreakGrey: 0, sceneBreakSpace: 1.4 * 12,
        headingDrop: 50 * mm, headings: [(14, 16 * mm), (13, 14 * mm)],
        sceneTitleSize: 11, sceneTitleAbove: 1.6 * 12, sceneTitleBelow: 12
    )

    var measure: CGFloat { page.width - inner - outer }
    /// The last baseline.
    var floor: CGFloat { page.height - bottom }
}

/// Sets a book as a PDF with CoreText: the same on the Mac as on iPad and iPhone.
struct BookTypesetter {
    private let book: BookDocument
    private let design: PrintDesign
    private let cover: URL?
    private let breaker: LineBreaker
    private let locale: Locale

    init(_ document: BookDocument, design: PrintDesign, cover: URL?) {
        book = document
        self.design = design
        self.cover = cover
        breaker = LineBreaker(language: document.manifest.language)
        locale = Locale(identifier: document.manifest.language)
    }

    /// One line of a page, with its place among the others.
    struct Row {
        /// `x` from the left margin.
        var texts: [(line: CTLine, x: CGFloat)]
        /// From its top edge to its baseline.
        var height: CGFloat
        /// From the baseline above it to its top edge; nothing at the top of a page.
        var above: CGFloat
        /// Doesn't stand last on a page: the next line goes with it.
        var keepsNext = false
        var stretch: CGFloat = 0
        var endsInHyphen = false
    }

    struct Page {
        var rows: [(row: Row, baseline: CGFloat)] = []
        /// What stands above the text, and the page's number below it.
        var head: String?
        var number: Int?
        var isCover = false
    }

    /// Chapters for the PDF's contents, with their page (from 0).
    private(set) var contents: [(title: String, page: Int, isInPart: Bool)] = []
    private(set) var pages: [Page] = []

    func write(to file: URL) throws {
        var set = self
        set.setPages()
        try set.draw(to: file)
    }

    // MARK: Type

    private static let strike = NSAttributedString.Key("ZadurStrike")
    private static let link = NSAttributedString.Key("ZadurLink")

    private func attributes(_ style: BookDocument.Style = [], size: CGFloat, italic: Bool = false, grey: CGFloat = 0, tracking: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        // Emphasis within italics is upright.
        let slanted = style.contains(.italic) != italic, bold = style.contains(.bold), fonts = design.fonts
        let name = style.contains(.code) ? "Menlo-Regular" : bold ? (slanted ? fonts.boldItalic : fonts.bold) : (slanted ? fonts.italic : fonts.regular)
        let font = CTFontCreateWithName(name as CFString, style.contains(.code) ? size * 0.85 : size, nil)
        var result: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font]
        if grey > 0 { result[.init(kCTForegroundColorAttributeName as String)] = CGColor(gray: grey, alpha: 1) }
        if tracking > 0 { result[.init(kCTKernAttributeName as String)] = tracking * size }
        if style.contains(.strike) { result[Self.strike] = true }
        return result
    }

    private func text(_ string: String, size: CGFloat, italic: Bool = false, grey: CGFloat = 0, tracking: CGFloat = 0) -> NSAttributedString {
        NSAttributedString(string: string, attributes: attributes(size: size, italic: italic, grey: grey, tracking: tracking))
    }

    private func text(_ inlines: [BookDocument.Inline], size: CGFloat, italic: Bool = false, grey: CGFloat = 0) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for inline in inlines {
            switch inline {
            case .text(let string, let style, let link):
                var attributes = attributes(style, size: size, italic: italic, grey: grey)
                if let link { attributes[Self.link] = link }
                result.append(NSAttributedString(string: string.replacingOccurrences(of: "\t", with: " "), attributes: attributes))
            case .lineBreak:
                result.append(text("\n", size: size, italic: italic))
            case .commentStart, .commentEnd:
                continue
            }
        }
        return result
    }

    // MARK: Text into lines

    /// Collects a section's lines from its blocks.
    private struct Column {
        let setter: BookTypesetter
        var rows: [Row] = []
        /// The space the block before wants below it.
        private var below: CGFloat = 0
        /// The next paragraph has no indent: it doesn't follow another one.
        private var isFresh = true

        init(_ setter: BookTypesetter) { self.setter = setter }

        struct Style {
            var size: CGFloat, indent: CGFloat, left: CGFloat, width: CGFloat
            var alignment: LineBreaker.Alignment
            var italic = false, grey: CGFloat = 0
        }

        /// The lines of one paragraph. Its first two and its last two stay together.
        mutating func add(_ lines: [LineBreaker.Line], size: CGFloat, left: CGFloat, above: CGFloat, below: CGFloat, keepsNext: Bool = false) {
            let leading = setter.design.leading * size
            for (index, line) in lines.enumerated() {
                rows.append(Row(
                    texts: [(line.text, left + line.x)], height: setter.design.lineHeight * size,
                    above: index == 0 ? max(above, self.below) : leading,
                    keepsNext: keepsNext || (lines.count > 1 && (index == 0 || index == lines.count - 2)),
                    stretch: line.stretch, endsInHyphen: line.endsInHyphen))
            }
            if !lines.isEmpty { self.below = below }
        }

        mutating func add(_ blocks: [BookDocument.Block], _ style: Style) {
            let design = setter.design, leading = design.leading * style.size
            for block in blocks {
                switch block {
                case .paragraph(let inlines):
                    let lines = setter.breaker.lines(
                        setter.text(inlines, size: style.size, italic: style.italic, grey: style.grey), width: style.width,
                        indent: isFresh ? 0 : style.indent, alignment: style.alignment, hyphenate: design.isBook)
                    add(lines, size: style.size, left: style.left, above: leading, below: leading)
                    if !lines.isEmpty { isFresh = false }
                case .quote(let inner):
                    var quoted = style
                    quoted.size = min(style.size, design.quoteSize)
                    quoted.indent = design.quoteIndent
                    quoted.left += design.quoteInset
                    quoted.width -= 2 * design.quoteInset
                    isFresh = true
                    below = max(below, design.quoteSpace)
                    add(inner, quoted)
                    below = max(below, design.quoteSpace)
                    isFresh = true
                case .list(let first, let items):
                    let hang = max(style.indent, 1.6 * style.size)
                    var inner = style
                    inner.left += hang
                    inner.width -= hang
                    for (index, item) in items.enumerated() {
                        isFresh = true
                        let start = rows.count
                        add(item, inner)
                        guard rows.count > start else { continue }
                        let marker = CTLineCreateWithAttributedString(setter.text(first.map { "\($0 + index)." } ?? "•", size: style.size))
                        rows[start].texts.append((marker, style.left + hang - LineBreaker.width(marker) - 0.45 * style.size))
                    }
                    isFresh = true
                case .heading(let inlines):
                    let title = design.isBook
                        ? setter.text(inlines.plainText.uppercased(with: setter.locale), size: design.sceneTitleSize, tracking: 0.08)
                        : setter.text(inlines, size: design.sceneTitleSize, italic: true)
                    let lines = setter.breaker.lines(title, width: design.measure, alignment: .centred, hyphenate: false, balanced: true)
                    add(lines, size: design.sceneTitleSize, left: 0, above: design.sceneTitleAbove, below: design.sceneTitleBelow, keepsNext: true)
                    isFresh = true
                case .sceneBreak:
                    let sign = setter.text(design.sceneBreak, size: design.size, grey: design.sceneBreakGrey)
                    add(setter.breaker.lines(sign, width: design.measure, alignment: .centred), size: design.size, left: 0,
                        above: design.sceneBreakSpace, below: design.sceneBreakSpace, keepsNext: true)
                    isFresh = true
                case .code(let code):
                    let size = style.size * 0.8
                    below = max(below, leading)
                    let source = BookDocument.Inline.text(code.replacingOccurrences(of: "\t", with: "    "), .code)
                    let lines = setter.breaker.lines(setter.text([source], size: size), width: style.width, alignment: .left, hyphenate: false)
                    add(lines, size: size, left: style.left, above: leading, below: leading)
                    isFresh = true
                }
            }
        }

        mutating func heading(_ title: String, level: Int) {
            let design = setter.design, look = design.headings[min(level, design.headings.count) - 1]
            let lines = setter.breaker.lines(setter.text(title, size: look.size, italic: design.isBook), width: design.measure,
                                             alignment: .centred, hyphenate: false, balanced: true)
            add(lines, size: look.size, left: 0, above: 0, below: look.space, keepsNext: true)
            isFresh = true
        }
    }

    /// Lines of the same kind one below the other, apart from the running text (title, imprint).
    private func rows(_ text: NSAttributedString, size: CGFloat, above: CGFloat, leading: CGFloat? = nil, alignment: LineBreaker.Alignment, balanced: Bool = false) -> [Row] {
        let gap = leading ?? design.leading * size
        return breaker.lines(text, width: design.measure, alignment: alignment, hyphenate: false, balanced: balanced).enumerated().map { index, line in
            Row(texts: [(line.text, line.x)], height: design.lineHeight * size, above: index == 0 ? above : gap)
        }
    }

    // MARK: Lines into pages

    /// `start`: the first row's top edge on the first page.
    private func paged(_ rows: [Row], from start: CGFloat) -> [Page] {
        var pages: [Page] = [], next = 0, edge = start
        while next < rows.count {
            var page = Page(), end = next, baseline = edge
            while end < rows.count {
                let row = rows[end]
                let place = baseline + (end == next ? 0 : row.above) + row.height
                if place > design.floor + 0.01, end > next { break }
                page.rows.append((row, place))
                baseline = place
                end += 1
            }
            if end < rows.count {
                // Back to a place where a page may end, if there's one.
                var last = end
                while last > next, rows[last - 1].keepsNext { last -= 1 }
                if last > next {
                    page.rows.removeLast(end - last)
                    end = last
                }
            }
            pages.append(page)
            next = end
            edge = design.top
        }
        return pages
    }

    private mutating func setPages() {
        pages = []
        if design.isBook {
            if cover != nil { pages += [Page(isCover: true), Page()] }
            pages += [bookTitle, imprint]
        } else {
            pages.append(manuscriptTitle)
        }
        let before = pages.count  // the numbers begin after the title
        let body = Column.Style(size: design.size, indent: design.indent, left: 0, width: design.measure, alignment: design.isBook ? .justified : .left)

        for section in book.sections {
            // A book's chapters, parts and pages begin on the right; the left page before stays empty.
            if design.isBook, (pages.count - before) % 2 == 1 { pages.append(Page()) }
            let outline = section.outline
            var column = Column(self), start = design.top, isBare = false, style = body
            if let heading = outline.heading {
                column.heading(heading, level: outline.level)
                start += design.headingDrop
            } else if case .page(let kind) = outline.role, !kind.hasHeading {
                // A dedication or a motto: alone on its page, in a book without head and number.
                isBare = design.isBook
                start += design.headingDrop
                style.indent = 0
                if kind == .dedication {
                    style.alignment = .centred
                    style.italic = true
                } else {
                    style.width = design.measure * (design.isBook ? 0.72 : 0.7)
                    style.left = design.measure - style.width
                    style.alignment = .right
                    style.size = design.quoteSize
                }
            }
            column.add(section.blocks, style)
            var set = paged(column.rows, from: start)
            if set.isEmpty { continue }
            if outline.heading != nil { contents.append((outline.name, pages.count, outline.isInPart)) }
            for index in set.indices where !isBare {
                let number = pages.count - before + index + 1
                set[index].number = number
                guard design.isBook else { continue }
                // None where a chapter begins; on the left who wrote it, on the right what it is.
                if index > 0 { set[index].head = number % 2 == 0 ? book.author : outline.heading ?? book.manifest.title }
            }
            pages += set
        }
    }

    // MARK: Title and imprint

    private var bookTitle: Page {
        var all = rows(text(book.author.uppercased(with: locale), size: 11, tracking: 0.08), size: 11, above: 0, alignment: .centred, balanced: true)
        all += rows(text(book.manifest.title, size: 22, italic: true), size: 22, above: all.isEmpty ? 0 : 32, alignment: .centred, balanced: true)
        return paged(all, from: design.top + 0.22 * (design.floor - design.top)).first ?? Page()
    }

    private var imprint: Page {
        let size: CGFloat = 8
        var lines = book.rights.map { [BookDocument.Inline.text($0)] } + [book.license, [.text(book.stamp.line)]]
        lines.append([.text("Gesetzt mit Zadur aus der Iowan Old Style.")])
        return atFoot(lines.flatMap { rows(text($0, size: size), size: size, above: design.leading * size, alignment: .left) })
    }

    /// The rows with the last one on the page's last line.
    private func atFoot(_ rows: [Row]) -> Page {
        var page = Page(), baseline = design.floor
        for row in rows.reversed() {
            page.rows.insert((row, baseline), at: 0)
            baseline -= row.height + row.above
        }
        return page
    }

    private var manuscriptTitle: Page {
        let grey: CGFloat = 110 / 255, small: CGFloat = 9
        let lines = [[BookDocument.Inline.text(book.stamp.line)]] + book.rights.map { [.text($0)] } + [book.license]
        var page = atFoot(lines.flatMap { rows(text($0, size: small, grey: grey), size: small, above: 0.65 * small, leading: 0.65 * small, alignment: .left) })
        let foot = page.rows.first.map { $0.baseline - $0.row.height } ?? design.floor

        func place(_ rows: [Row], from edge: CGFloat) -> CGFloat {
            var baseline = edge
            for (index, row) in rows.enumerated() {
                baseline += (index == 0 ? 0 : row.above) + row.height
                page.rows.append((row, baseline))
            }
            return baseline
        }
        let names = book.manifest.authors.filter { !$0.isEmpty }.joined(separator: "\n")
        let top = place(rows(text(names, size: 12), size: 12, above: 0, leading: 0.65 * 12, alignment: .left), from: design.top)

        var middle = rows(text(book.manifest.title, size: 20), size: 20, above: 0, leading: 0.65 * 20, alignment: .centred, balanced: true)
        middle += rows(text(book.author, size: 12), size: 12, above: 32.5, leading: 0.65 * 12, alignment: .centred, balanced: true)
        let words = book.stamp.words.formatted(.number.locale(Locale(identifier: "de_DE")))
        middle += rows(text(book.stamp.words == 1 ? "1 Wort" : "ca. \(words) Wörter", size: 11), size: 11, above: 43.8, alignment: .centred)
        let height = middle.enumerated().reduce(0) { $0 + $1.element.height + ($1.offset == 0 ? 0 : $1.element.above) }
        _ = place(middle, from: max(top + 20, (top + foot - height) / 2))
        return page
    }

    // MARK: Drawing

    private func draw(to file: URL) throws {
        var box = CGRect(origin: .zero, size: design.page)
        let info: [CFString: Any] = [
            kCGPDFContextTitle: book.manifest.title, kCGPDFContextAuthor: book.author,
            kCGPDFContextSubject: book.stamp.line, kCGPDFContextCreator: "Zadur",
        ]
        guard let pdf = CGContext(file as CFURL, mediaBox: &box, info as CFDictionary) else { throw BookExport.Problem.cannotWrite(file.lastPathComponent) }
        let front = pages.count - numberedPages
        for (index, page) in pages.enumerated() {
            autoreleasepool {
                pdf.beginPDFPage(nil)
                if page.isCover { drawCover(in: pdf) }
                // A right-hand page has the spine on its left.
                let left = (index - front) % 2 == 0 ? design.inner : design.outer
                for (row, baseline) in page.rows {
                    for (line, x) in row.texts { draw(line, x: left + x, baseline: baseline, in: pdf) }
                }
                if design.isBook { drawBookMargins(page, left: left, in: pdf) } else if page.number != nil { drawManuscriptMargins(page, left: left, in: pdf) }
                pdf.endPDFPage()
            }
        }
        if !contents.isEmpty { CGPDFContextSetOutline(pdf, outline as CFDictionary) }
        pdf.closePDF()
        guard FileManager.default.fileExists(atPath: file.path) else { throw BookExport.Problem.cannotWrite(file.lastPathComponent) }
    }

    /// The pages after the title and the imprint.
    private var numberedPages: Int { pages.count - (design.isBook ? (cover == nil ? 2 : 4) : 1) }

    private func drawBookMargins(_ page: Page, left: CGFloat, in pdf: CGContext) {
        if let head = page.head, !head.isEmpty, let number = page.number {
            let size: CGFloat = 8
            var line = CTLineCreateWithAttributedString(text(head.uppercased(with: locale), size: size, tracking: 0.06))
            if LineBreaker.width(line) > design.measure {
                let more = CTLineCreateWithAttributedString(text("…", size: size))
                line = CTLineCreateTruncatedLine(line, Double(design.measure), .end, more) ?? line
            }
            let x = number % 2 == 0 ? 0 : design.measure - LineBreaker.width(line) + 0.06 * size
            draw(line, x: left + x, baseline: design.top * 0.7, in: pdf)
        }
        if let number = page.number {
            let line = CTLineCreateWithAttributedString(text("\(number)", size: 8.5))
            draw(line, x: left + (design.measure - LineBreaker.width(line)) / 2, baseline: design.floor + 0.3 * design.bottom + 8.5 * design.lineHeight, in: pdf)
        }
    }

    private func drawManuscriptMargins(_ page: Page, left: CGFloat, in pdf: CGContext) {
        func right(_ text: NSAttributedString, _ baseline: CGFloat) {
            var line = CTLineCreateWithAttributedString(text)
            if LineBreaker.width(line) > design.measure { line = CTLineCreateTruncatedLine(line, Double(design.measure), .start, nil) ?? line }
            draw(line, x: left + design.measure - LineBreaker.width(line), baseline: baseline, in: pdf)
        }
        let head = [book.author, book.manifest.title, page.number.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        right(text(head, size: 10), design.top * 0.7)
        right(text(book.stamp.line, size: 8, grey: 110 / 255), design.floor + 0.3 * design.bottom + 8 * design.lineHeight)
    }

    private func draw(_ line: CTLine, x: CGFloat, baseline: CGFloat, in pdf: CGContext) {
        let y = design.page.height - baseline
        pdf.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, pdf)
        // CoreText draws neither links nor lines through text by itself.
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let isStruck = attributes[Self.strike.rawValue] != nil, link = attributes[Self.link.rawValue] as? URL
            guard isStruck || link != nil else { continue }
            var start = CGPoint.zero, ascent: CGFloat = 0, descent: CGFloat = 0
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &start)
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
            if isStruck { pdf.fill([CGRect(x: x + start.x, y: y + ascent * 0.24, width: width, height: max(0.4, ascent * 0.05))]) }
            if let link { pdf.setURL(link as CFURL, for: CGRect(x: x + start.x, y: y - descent, width: width, height: ascent + descent)) }
        }
    }

    /// The cover fills the first page, cut at the edges where its shape differs.
    private func drawCover(in pdf: CGContext) {
        guard let cover, let image = coverImage(cover) else { return }
        let size = CGSize(width: image.width, height: image.height)
        let scale = max(design.page.width / size.width, design.page.height / size.height)
        let width = size.width * scale, height = size.height * scale
        pdf.saveGState()
        pdf.clip(to: CGRect(origin: .zero, size: design.page))
        pdf.draw(image, in: CGRect(x: (design.page.width - width) / 2, y: (design.page.height - height) / 2, width: width, height: height))
        pdf.restoreGState()
    }

    /// Enough pixels for 300 dpi, as a JPEG where it can be one: the PDF takes that over as it is.
    private func coverImage(_ cover: URL) -> CGImage? {
        guard let image = CoverFile.image(from: cover, maxPixels: 3000) else { return nil }
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard isOpaque, let jpeg = try? CoverFile.jpeg(from: cover, maxPixels: 3000), let provider = CGDataProvider(data: jpeg as CFData) else { return image }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) ?? image
    }

    /// The chapters in the sidebar of a PDF reader.
    private var outline: [CFString: Any] {
        func entry(_ title: String, _ page: Int, _ inner: [[CFString: Any]]) -> [CFString: Any] {
            var result: [CFString: Any] = [kCGPDFOutlineTitle: title, kCGPDFOutlineDestination: page + 1]
            if !inner.isEmpty { result[kCGPDFOutlineChildren] = inner }
            return result
        }
        var top: [(title: String, page: Int, inner: [[CFString: Any]])] = []
        for item in contents {
            if item.isInPart, !top.isEmpty { top[top.count - 1].inner.append(entry(item.title, item.page, [])) } else { top.append((item.title, item.page, [])) }
        }
        return [kCGPDFOutlineChildren: top.map { entry($0.title, $0.page, $0.inner) }]
    }
}

extension BookTypesetter {
    /// The pages without drawing them, for tests.
    func set() -> BookTypesetter {
        var set = self
        set.setPages()
        return set
    }
}
