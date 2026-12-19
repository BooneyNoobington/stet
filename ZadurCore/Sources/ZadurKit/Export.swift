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
    package var tagName: String {
        switch self {
        case .pdfManuscript: "pdf-manuskript"
        case .pdfBook: "pdf-buch"
        case .epub: "epub"
        case .docx: "docx"
        case .odt: "odt"
        case .markdown: "markdown"
        }
    }

    /// On the Mac, which makes its files with Pandoc and Typst.
    package var needsTypst: Bool { self == .pdfManuscript || self == .pdfBook }
    package var needsPandoc: Bool { self != .markdown }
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

    var keepsComments: Bool { commentsAsAnnotations && format.supportsWordComments }
}

/// Which version an export shows.
public struct ExportStamp: Equatable {
    public var commit: String
    public var date: Date
    public var versionName: String
    public var words: Int

    public init(commit: String, date: Date, versionName: String, words: Int) {
        self.commit = commit
        self.date = date
        self.versionName = versionName
        self.words = words
    }

    public var shortCommit: String { String(commit.prefix(7)) }

    public var year: Int { Calendar.current.component(.year, from: date) }

    public var dateText: String {
        date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "de_DE")))
    }

    public var line: String {
        let version = versionName == BookVersions.mainVersionName ? "" : " (\(versionName))"
        return "Fassung \(shortCommit)\(version) vom \(dateText)"
    }
}

// MARK: - What goes into an export

/// What an export needs of a book; the Mac's `Book` and Zadur mobile's book each give one.
public struct BookContent {
    public let manifest: Manifest
    /// The book's folder, for its cover and stylesheet.
    public let folder: URL
    public let readScene: (String) throws -> SceneFile

    public init(manifest: Manifest, folder: URL, readScene: @escaping (String) throws -> SceneFile) {
        self.manifest = manifest
        self.folder = folder
        self.readScene = readScene
    }
}

/// The finished book's parts in their order, with their scenes still as Markdown: book pages in
/// front, parts and chapters, book pages at the back. Every format is made from it.
struct BookOutline {
    struct Scene: Equatable {
        /// Only if the export shows scene titles.
        var title: String?
        var body: String
    }

    struct Section: Equatable {
        enum Role: Equatable { case part, chapter, page(PageKind) }
        var role: Role
        /// 1, or 2 for the chapters of a book with parts.
        var level = 1
        /// What it's called, also if that isn't shown (a dedication).
        var name: String
        /// What stands above it; nil for a dedication, a motto and a page without a title.
        var heading: String?
        var isInPart = false
        var scenes: [Scene] = []
    }

    private(set) var sections: [Section] = []
    let hasParts: Bool

    init(_ content: BookContent, options: ExportOptions) {
        let manifest = content.manifest
        hasParts = manifest.structure.contains { if case .part = $0 { true } else { false } }

        /// Nil if there's nothing to show: a scene that's only planned, or only a note to oneself.
        func scene(_ id: String, withTitle: Bool) -> (title: String?, scene: Scene)? {
            guard let file = try? content.readScene(id) else { return nil }
            let body = file.body.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = withTitle ? file.title : nil
            let shown = options.keepsComments ? body : TextStats.stripComments(body).trimmingCharacters(in: .whitespacesAndNewlines)
            return shown.isEmpty && title == nil ? nil : (file.title, Scene(title: title, body: body))
        }

        func page(_ page: BookPage) -> Section? {
            guard let found = scene(page.sceneID, withTitle: false) else { return nil }
            let kind = page.pageKind
            let name = found.title ?? kind.title(language: manifest.language)
            let isUntitled = !kind.hasHeading || (kind == .page && found.title == nil)
            return Section(role: .page(kind), name: name, heading: isUntitled ? nil : name, scenes: [found.scene])
        }

        func chapter(_ chapter: Chapter, isInPart: Bool) -> Section {
            Section(role: .chapter, level: hasParts ? 2 : 1, name: chapter.title, heading: chapter.title, isInPart: isInPart,
                    scenes: chapter.sceneIDs.compactMap { scene($0, withTitle: options.sceneTitles)?.scene })
        }

        sections += manifest.front.compactMap(page)
        for node in manifest.structure {
            switch node {
            case .chapter(let single):
                sections.append(chapter(single, isInPart: false))
            case .part(let part):
                sections.append(Section(role: .part, name: part.title, heading: part.title))
                sections += part.chapters.map { chapter($0, isInPart: true) }
            }
        }
        sections += manifest.back.compactMap(page)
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

    public static func build(_ content: BookContent, options: ExportOptions, stamp: ExportStamp, extra: [String: String] = [:]) -> String {
        let target = target(for: options.format), manifest = content.manifest
        let outline = BookOutline(content, options: options)
        var blocks: [String] = [metadata(manifest, options: options, stamp: stamp, extra: extra)]
        var commentID = 0

        func prose(_ body: String) -> String {
            // Typography first: the comment spans added afterwards carry attributes in straight quotes.
            let text = Typography.apply(body, quotes: options.quotes)
            return options.keepsComments
                ? annotations(text, author: manifest.authors.first ?? "Zadur", nextID: &commentID)
                : TextStats.stripComments(text)
        }

        // A book page (Crea §3.4): with a heading like a chapter's, or (dedication, motto) on a
        // page of its own, which zadur.lua sets for each format.
        func pageBlocks(_ page: BookOutline.Section, _ kind: PageKind) {
            let text = page.scenes.map { prose($0.body) }
            if let heading = page.heading {
                let type = kind.epubType.map { " epub:type=\($0)" } ?? ""
                blocks.append("# " + escapeHeading(heading) + (target == .markdown ? " {.unnumbered}" : " {.unnumbered .zadur-page\(type)}"))
                blocks += text
            } else {
                let name = kind.hasHeading ? "untitled" : kind.rawValue
                blocks.append("::: {.zadur-\(name) title=\"\(page.name.replacingOccurrences(of: "\"", with: "'"))\"}")
                blocks += text
                blocks.append(":::")
            }
        }

        if target == .wordProcessor {
            // No template page for the imprint: the statement and the licence under the title.
            blocks.append("::: {custom-style=\"Impressum\"}")
            blocks.append(markdownLines(manifest.rightsStatement(fallbackYear: stamp.year)))
            blocks.append(BookLicense.statement(manifest.license, language: manifest.language))
            blocks.append(":::")
        }

        // A scene's title is smaller than a chapter's, also in books without parts: there a second
        // level would begin a page in the templates for print and e-books.
        func sceneHeading(_ section: BookOutline.Section) -> String {
            String(repeating: "#", count: target == .typst || target == .html ? 3 : section.level + 1) + " "
        }

        for section in outline.sections {
            switch section.role {
            case .page(let kind):
                pageBlocks(section, kind)
            case .part:
                blocks.append("# " + escapeHeading(section.name) + " {.part}")
            case .chapter:
                blocks.append(String(repeating: "#", count: section.level) + " " + escapeHeading(section.name))
                for (index, scene) in section.scenes.enumerated() {
                    if index > 0 { blocks.append(sceneBreak(target, format: options.format)) }
                    if let title = scene.title { blocks.append(sceneHeading(section) + escapeHeading(title) + " {.unnumbered .scene-title}") }
                    blocks.append(prose(scene.body))
                }
            }
        }
        if target == .html {
            blocks.append("# Über diese Ausgabe {.unnumbered .colophon}")
            blocks.append(markdownLines(manifest.rightsStatement(fallbackYear: stamp.year)))
            blocks.append(BookLicense.statement(manifest.license, language: manifest.language))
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
