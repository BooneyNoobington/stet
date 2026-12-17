import Foundation
import Yams

// MARK: - Formats and options

public enum ExportFormat: String, CaseIterable, Identifiable {
    case pdfManuscript, pdfBook, epub, docx, odt, markdown

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .pdfManuscript: "PDF – Manuskript"
        case .pdfBook: "PDF – Buch"
        case .epub: "ePUB"
        case .docx: "Word (.docx)"
        case .odt: "OpenDocument (.odt)"
        case .markdown: "Markdown (zusammengeführt)"
        }
    }

    public var detail: String {
        switch self {
        case .pdfManuscript: "A4, Times 12 pt, großer Zeilenabstand, Kopfzeile mit Name, Titel und Seite – zum Ausdrucken und Anmerken."
        case .pdfBook: "Buchsatz 13,5 × 21 cm, Blocksatz mit Silbentrennung, Kolumnentitel, Kapitel auf rechten Seiten."
        case .epub: "E-Book mit Inhaltsverzeichnis, Cover und deinem Stylesheet."
        case .docx: "Für Word und LibreOffice; Kommentare können als Word-Kommentare mit."
        case .odt: "Für LibreOffice und andere Textverarbeitungen."
        case .markdown: "Alle Szenen in einer Datei, mit Kapitelüberschriften."
        }
    }

    public var fileExtension: String {
        switch self {
        case .pdfManuscript, .pdfBook: "pdf"
        case .epub: "epub"
        case .docx: "docx"
        case .odt: "odt"
        case .markdown: "md"
        }
    }

    /// Short name for the export tag (`export/2026-11-20-pdf-manuskript`).
    var tagName: String {
        switch self {
        case .pdfManuscript: "pdf-manuskript"
        case .pdfBook: "pdf-buch"
        case .epub: "epub"
        case .docx: "docx"
        case .odt: "odt"
        case .markdown: "markdown"
        }
    }

    var needsTypst: Bool { self == .pdfManuscript || self == .pdfBook }
    var needsPandoc: Bool { self != .markdown }
    public var supportsWordComments: Bool { self == .docx || self == .odt }
}

extension Typography {
    /// For exports: typographic quotes (see `quotes(_:style:)`), dashes between spaces and
    /// ellipses — the same rules as typing in the editor.
    public static func apply(_ text: String, quotes: ExportQuotes) -> String {
        guard let style = quotes.style else { return text }
        return self.quotes(dashesAndEllipses(text), style: style)
    }
}

public enum ExportQuotes: String, CaseIterable, Identifiable {
    case guillemets, de, en, keep
    public var id: String { rawValue }
    public var label: String { style?.label ?? "unverändert" }

    public init(_ style: QuoteStyle) {
        switch style {
        case .guillemets: self = .guillemets
        case .de: self = .de
        case .en: self = .en
        }
    }

    /// nil: the text's quotes stay as they are.
    public var style: QuoteStyle? {
        switch self {
        case .guillemets: .guillemets
        case .de: .de
        case .en: .en
        case .keep: nil
        }
    }
}

public struct ExportOptions: Equatable {
    public var format: ExportFormat
    public var quotes: ExportQuotes
    /// docx/odt: carry comments and TODOs along as comments of the word processor.
    public var commentsAsAnnotations = false
    /// Show scene titles as small headings.
    public var sceneTitles = false

    public init(format: ExportFormat, quotes: ExportQuotes = .guillemets) {
        self.format = format
        self.quotes = quotes
    }
}

/// Which version an export shows.
public struct ExportStamp: Equatable {
    public var commit: String
    public var date: Date
    public var versionName: String
    public var words: Int

    public var shortCommit: String { String(commit.prefix(7)) }

    public var year: Int { Calendar.current.component(.year, from: date) }

    public var dateText: String {
        date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "de_DE")))
    }

    public var line: String {
        let version = versionName == "Hauptfassung" ? "" : " (\(versionName))"
        return "Fassung \(shortCommit)\(version) vom \(dateText)"
    }
}

// MARK: - Combined Markdown

/// Builds the one Markdown document an export starts from: metadata, parts/chapters as
/// headings, scenes with scene breaks, comments removed (or turned into word-processor comments).
public enum CombinedMarkdown {
    public enum Target: Equatable { case typst, html, wordProcessor, markdown }

    public static func target(for format: ExportFormat) -> Target {
        switch format {
        case .pdfManuscript, .pdfBook: .typst
        case .epub: .html
        case .docx, .odt: .wordProcessor
        case .markdown: .markdown
        }
    }

    public static func build(_ book: Book, options: ExportOptions, stamp: ExportStamp, extra: [String: String] = [:]) -> String {
        let target = target(for: options.format)
        var blocks: [String] = [metadata(book.manifest, options: options, stamp: stamp, extra: extra)]
        var commentID = 0
        let hasParts = book.manifest.structure.contains { if case .part = $0 { return true } else { return false } }

        func prose(_ body: String) -> String {
            // Typography first: the comment spans added afterwards carry attributes in straight quotes.
            let text = Typography.apply(body, quotes: options.quotes)
            return options.commentsAsAnnotations && target == .wordProcessor
                ? annotations(text, author: book.manifest.authors.first ?? "Zadur", nextID: &commentID)
                : TextStats.stripComments(text)
        }

        // A book page (Crea §3.4): with a heading like a chapter's, or (dedication, motto) on a
        // page of its own, which zadur.lua sets for each format.
        func pageBlocks(_ page: BookPage) {
            guard let scene = try? book.readScene(page.sceneID) else { return }
            let body = scene.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            let kind = page.pageKind
            let title = scene.title ?? (kind == .page ? nil : kind.title(language: book.manifest.language))
            if kind.hasHeading, let title {
                let type = kind.epubType.map { " epub:type=\($0)" } ?? ""
                blocks.append("# " + escapeHeading(title) + (target == .markdown ? " {.unnumbered}" : " {.unnumbered .zadur-page\(type)}"))
                blocks.append(prose(body))
            } else {
                let name = kind.hasHeading ? "untitled" : kind.rawValue
                let label = (title ?? kind.title(language: book.manifest.language)).replacingOccurrences(of: "\"", with: "'")
                blocks.append("::: {.zadur-\(name) title=\"\(label)\"}")
                blocks.append(prose(body))
                blocks.append(":::")
            }
        }

        if target == .wordProcessor {
            // No template page for the imprint: the statement and the licence under the title.
            blocks.append("::: {custom-style=\"Impressum\"}")
            blocks.append(markdownLines(book.manifest.rightsStatement(fallbackYear: stamp.year)))
            blocks.append(BookLicense.statement(book.manifest.license, language: book.manifest.language))
            blocks.append(":::")
        }
        book.manifest.front.forEach(pageBlocks)

        func chapterBlocks(_ chapter: Chapter, level: Int) {
            blocks.append(String(repeating: "#", count: level) + " " + escapeHeading(chapter.title))
            var first = true
            for id in chapter.sceneIDs {
                guard let scene = try? book.readScene(id) else { continue }
                let body = scene.body.trimmingCharacters(in: .whitespacesAndNewlines)
                if body.isEmpty && scene.title == nil { continue }
                if !first { blocks.append(sceneBreak(target, format: options.format)) }
                first = false
                if options.sceneTitles, let title = scene.title {
                    blocks.append(String(repeating: "#", count: level + 1) + " " + escapeHeading(title) + " {.unnumbered .scene-title}")
                }
                blocks.append(prose(body))
            }
        }

        for node in book.manifest.structure {
            switch node {
            case .chapter(let chapter):
                chapterBlocks(chapter, level: hasParts ? 2 : 1)
            case .part(let part):
                blocks.append("# " + escapeHeading(part.title) + " {.part}")
                for chapter in part.chapters { chapterBlocks(chapter, level: 2) }
            }
        }
        book.manifest.back.forEach(pageBlocks)
        if target == .html {
            blocks.append("# Über diese Ausgabe {.unnumbered .colophon}")
            blocks.append(markdownLines(book.manifest.rightsStatement(fallbackYear: stamp.year)))
            blocks.append(BookLicense.statement(book.manifest.license, language: book.manifest.language))
            blocks.append(stamp.line + ". Gesetzt mit Zadur.")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    static func metadata(_ manifest: Manifest, options: ExportOptions, stamp: ExportStamp, extra: [String: String] = [:]) -> String {
        // Always quoted: "1.530" or a title like "1984" must stay text, not become numbers.
        func Node(_ value: String) -> Yams.Node { Yams.Node(value, Tag(.str), .doubleQuoted) }
        func Node(_ values: [Yams.Node]) -> Yams.Node { Yams.Node(values) }
        let parts = manifest.language.split(separator: "-")
        var pairs: [(Yams.Node, Yams.Node)] = [
            ("title", Node(manifest.title)),
            ("author", Node(manifest.authors.map { Node($0) })),
            ("lang", Node(manifest.language)),
            ("typst-lang", Node(String(parts.first ?? "de").lowercased())),
            ("zadur-version", Node(stamp.shortCommit)),
            ("zadur-version-line", Node(stamp.line)),
            ("zadur-date", Node(stamp.dateText)),
            ("zadur-words", Node(stamp.words.formatted(.number.locale(Locale(identifier: "de_DE"))))),
            ("zadur-year", Node(String(manifest.year ?? stamp.year))),
            // The imprint (Crea §3.3): Markdown, so a template gets it in its own format.
            ("zadur-rights", Node(markdownLines(manifest.rightsStatement(fallbackYear: stamp.year)))),
            ("zadur-license", Node(BookLicense.statement(manifest.license, language: manifest.language))),
        ]
        if options.format == .epub {
            // dc:rights, and the e-book's title page.
            let rights = manifest.rightsStatement(fallbackYear: stamp.year).replacingOccurrences(of: "\n", with: " · ")
            pairs.append(("rights", Node(rights + " · " + BookLicense.statement(manifest.license, language: manifest.language, link: false))))
        }
        if parts.count > 1 { pairs.append(("typst-region", Node(String(parts[1]).uppercased()))) }
        if options.quotes == .keep { pairs.append(("zadur-keep-quotes", Node("true"))) }
        if options.format == .docx || options.format == .odt { pairs.append(("date", Node(stamp.line))) }
        if options.format == .epub { pairs.append(("description", Node(stamp.line))) }
        for (key, value) in extra.sorted(by: { $0.key < $1.key }) { pairs.append((Yams.Node(key), Node(value))) }
        return "---\n" + Manifest.emit(Yams.Node(pairs)) + "---"
    }

    /// Line breaks kept: a Markdown hard break at the end of every line but the last.
    static func markdownLines(_ text: String) -> String {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\\\n")
    }

    static func sceneBreak(_ target: Target, format: ExportFormat) -> String {
        switch target {
        case .typst: "```{=typst}\n#scenebreak()\n```"
        case .html: "```{=html}\n<p class=\"scene-break\">⁂</p>\n```"
        case .wordProcessor: "::: {custom-style=\"Szenenwechsel\"}\n\\#\n:::"
        case .markdown: "* * *"
        }
    }

    static func escapeHeading(_ text: String) -> String {
        text.replacingOccurrences(of: "{", with: "\\{").replacingOccurrences(of: "#", with: "\\#")
    }

    /// CriticMarkup → Pandoc's comment spans, which the docx/odt writers turn into real comments.
    static func annotations(_ text: String, author fallback: String, nextID: inout Int) -> String {
        let pattern = try! NSRegularExpression(pattern: #"\{==([^\n]*?)==\}\{>>([^\n]*?)<<\}|\{>>([^\n]*?)<<\}"#)
        var result = ""
        var last = text.startIndex
        let date = ISO8601DateFormatter().string(from: Date())
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            result += text[last..<range.lowerBound]
            func group(_ i: Int) -> String? { Range(match.range(at: i), in: text).map { String(text[$0]) } }
            let highlighted = group(1) ?? ""
            var comment = (group(2) ?? group(3) ?? "").trimmingCharacters(in: .whitespaces)
            var author = fallback
            if let at = comment.firstMatch(of: #/^@([^:]{1,40}):\s*/#) {
                author = String(at.1)
                comment = String(comment[at.range.upperBound...])
            }
            let id = nextID
            nextID += 1
            let escapedComment = comment.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            let escapedAuthor = author.replacingOccurrences(of: "\"", with: "'")
            result += "[\(escapedComment)]{.comment-start id=\"\(id)\" author=\"\(escapedAuthor)\" date=\"\(date)\"}"
            result += highlighted
            result += "[]{.comment-end id=\"\(id)\"}"
            last = range.upperBound
        }
        result += text[last...]
        return TextStats.stripComments(result)
    }
}

extension PageKind {
    /// The page's role in an e-book (EPUB 3 structural semantics); nil for other pages.
    var epubType: String? {
        switch self {
        case .dedication: "dedication"
        case .epigraph: "epigraph"
        case .foreword: "foreword"
        case .afterword: "afterword"
        case .acknowledgements: "acknowledgments"
        case .page: nil
        }
    }
}
