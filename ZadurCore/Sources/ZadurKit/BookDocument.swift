import Foundation

/// The finished book as Zadur's own export sees it: sections in their order, their Markdown read
/// into paragraphs, quotes, lists and scene breaks. ePUB, Word and both PDFs are written from it.
///
/// Markdown is read by Foundation's parser (CommonMark with GitHub's additions), so nothing has
/// to be loaded or licensed. What a book has no use for is dropped (HTML) or becomes its text
/// (images their caption, links without an address, tables their cells).
struct BookDocument {
    struct Style: OptionSet, Hashable {
        let rawValue: Int
        static let italic = Style(rawValue: 1), bold = Style(rawValue: 2), strike = Style(rawValue: 4), code = Style(rawValue: 8)
    }

    enum Inline: Equatable {
        case text(String, Style = [], link: URL? = nil)
        case lineBreak
        /// Around the passage a comment is about (its number in `comments`).
        case commentStart(Int), commentEnd(Int)
    }

    indirect enum Block: Equatable {
        case paragraph([Inline])
        case quote([Block])
        /// `from`: the first number; nil for bullets.
        case list(from: Int?, items: [[Block]])
        /// A scene's title, or a heading written in a scene.
        case heading([Inline])
        case sceneBreak
        case code(String)
    }

    struct Section {
        var outline: BookOutline.Section
        var blocks: [Block]
    }

    struct Comment: Equatable {
        var author: String
        var text: String
    }

    let manifest: Manifest
    let stamp: ExportStamp
    let hasParts: Bool
    private(set) var sections: [Section] = []
    private(set) var comments: [Comment] = []

    init(_ content: BookContent, options: ExportOptions, stamp: ExportStamp) {
        manifest = content.manifest
        self.stamp = stamp
        let outline = BookOutline(content, options: options)
        hasParts = outline.hasParts
        let fallback = manifest.authors.first ?? "Zadur"
        for section in outline.sections {
            var blocks: [Block] = []
            for (index, scene) in section.scenes.enumerated() {
                if index > 0 { blocks.append(.sceneBreak) }
                if let title = scene.title { blocks.append(.heading([.text(title)])) }
                var text = Self.withoutMarks(Typography.apply(scene.body, quotes: options.quotes))
                if options.keepsComments { text = Self.marking(text, author: fallback, comments: &comments) }
                blocks += MarkdownReader.blocks(TextStats.stripComments(text))
            }
            sections.append(Section(outline: section, blocks: blocks))
        }
    }

    var author: String { manifest.authors.filter { !$0.isEmpty }.joined(separator: ", ") }
    var isGerman: Bool { BookLicense.isGerman(manifest.language) }

    /// The imprint's lines about the rights: the statement, then the licence.
    var rights: [String] {
        manifest.rightsStatement(fallbackYear: stamp.year).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The licence with its address, as text with a link.
    var license: [Inline] {
        let text = BookLicense.statement(manifest.license, language: manifest.language, link: false)
        guard let url = BookLicense.known(manifest.license)?.url(language: manifest.language), text.hasSuffix(url.absoluteString) else { return [.text(text)] }
        return [.text(String(text.dropLast(url.absoluteString.count))), .text(url.absoluteString, link: url)]
    }

    // MARK: Comments

    // A comment's place travels through the Markdown parser as characters no font or keyboard has
    // (Unicode's private use area): a start or an end, then the comment's number in digits of the
    // same kind.
    static let startMark: Character = "\u{E000}", endMark: Character = "\u{E001}"
    private static let digits: [Character] = (0..<10).map { Character(Unicode.Scalar(0xE010 + $0)!) }

    static func digit(_ character: Character) -> Int? { digits.firstIndex(of: character) }

    /// Should a text have such characters of its own, they go.
    private static func withoutMarks(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0xE000...0xE01F).contains($0.value) }) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0xE000...0xE01F).contains($0.value) }))
    }

    private static func marking(_ text: String, author fallback: String, comments: inout [Comment]) -> String {
        let source = text as NSString
        var result = "", last = 0
        for note in CriticMarkup.notes(in: text, sceneID: "", sceneTitle: "") {
            result += source.substring(with: NSRange(location: last, length: note.from - last))
            let number = String(String(comments.count).map { digits[$0.wholeNumberValue ?? 0] })
            comments.append(Comment(author: note.author ?? fallback, text: (note.kind == .todo ? "TODO: " : "") + note.text))
            result += String(startMark) + number + (note.highlighted ?? "") + String(endMark) + number
            last = note.to
        }
        return result + source.substring(from: last)
    }
}

extension [BookDocument.Inline] {
    var plainText: String {
        map { if case .text(let text, _, _) = $0 { text } else if case .lineBreak = $0 { "\n" } else { "" } }.joined()
    }

    /// Whether there's anything to read (not only a comment's marks).
    var hasText: Bool { !plainText.allSatisfy(\.isWhitespace) }
}

// MARK: - Markdown

/// Reads a scene's Markdown into blocks.
enum MarkdownReader {
    typealias Block = BookDocument.Block
    typealias Inline = BookDocument.Inline

    static func blocks(_ markdown: String) -> [Block] {
        // Footnotes aren't in this Markdown; unescaped, `[^1]: Wort` would be taken for a link's
        // address and vanish. So they stay as they are written.
        let source = markdown.replacingOccurrences(of: "<!--(?s:.*?)-->", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^", with: "\\[^")
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return markdown.components(separatedBy: "\n\n").filter { !$0.allSatisfy(\.isWhitespace) }.map { .paragraph([.text($0)]) }
        }
        let root = Node(kind: nil, identity: -1)
        for run in parsed.runs {
            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.blockHTML) || inline.contains(.inlineHTML) { continue }
            let path = run.presentationIntent?.components.reversed() ?? []
            root.add(inlines(String(parsed[run.range].characters), inline, link: run.link), along: path[...])
        }
        return settlingMarks(root.blocks())
    }

    /// One run's text, with the line breaks and comment marks in it as what they are.
    private static func inlines(_ text: String, _ intent: InlinePresentationIntent, link: URL?) -> [Inline] {
        if intent.contains(.lineBreak) { return [.lineBreak] }
        if intent.contains(.softBreak) { return [.text(" ")] }
        var style: BookDocument.Style = []
        if intent.contains(.emphasized) { style.insert(.italic) }
        if intent.contains(.stronglyEmphasized) { style.insert(.bold) }
        if intent.contains(.strikethrough) { style.insert(.strike) }
        if intent.contains(.code) { style.insert(.code) }
        // Only addresses that lead somewhere outside the book's folder.
        let target = link.flatMap { ["http", "https", "mailto"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }

        var result: [Inline] = [], plain = ""
        func flush() {
            if !plain.isEmpty { result.append(.text(plain, style, link: target)) }
            plain = ""
        }
        var rest = text[...]
        while let character = rest.popFirst() {
            guard character == BookDocument.startMark || character == BookDocument.endMark else {
                plain.append(character)
                continue
            }
            flush()
            var number = 0
            while let next = rest.first, let digit = BookDocument.digit(next) {
                number = number * 10 + digit
                rest.removeFirst()
            }
            result.append(character == BookDocument.startMark ? .commentStart(number) : .commentEnd(number))
        }
        flush()
        return result
    }

    /// A comment on a line of its own has no paragraph to stand at: it goes to the next one, or
    /// at the end to the last.
    private static func settlingMarks(_ blocks: [Block]) -> [Block] {
        var result: [Block] = [], waiting: [Inline] = []
        for block in blocks {
            guard case .paragraph(let inlines) = block else {
                result.append(block)
                continue
            }
            if inlines.hasText {
                result.append(.paragraph(waiting + inlines))
                waiting = []
            } else {
                waiting += inlines.filter { if case .text = $0 { false } else { $0 != .lineBreak } }
            }
        }
        if !waiting.isEmpty {
            if let last = result.lastIndex(where: { if case .paragraph = $0 { true } else { false } }), case .paragraph(let inlines) = result[last] {
                result[last] = .paragraph(inlines + waiting)
            } else {
                result.append(.paragraph(waiting))
            }
        }
        return result
    }

    /// The parser hands over runs, each with the blocks it stands in; this puts the tree together.
    private final class Node {
        let kind: PresentationIntent.Kind?
        let identity: Int
        var children: [Node] = []
        var inlines: [Inline] = []

        init(kind: PresentationIntent.Kind?, identity: Int) {
            self.kind = kind
            self.identity = identity
        }

        func add(_ new: [Inline], along path: ArraySlice<PresentationIntent.IntentType>) {
            guard let next = path.first else {
                inlines += new
                return
            }
            if children.last?.identity != next.identity { children.append(Node(kind: next.kind, identity: next.identity)) }
            children.last!.add(new, along: path.dropFirst())
        }

        func blocks() -> [Block] {
            // Text outside any block: none is known, but none shall be lost.
            (inlines.hasText ? [.paragraph(inlines)] : []) + children.flatMap { $0.block() }
        }

        private func block() -> [Block] {
            switch kind {
            case .header:
                return inlines.hasText ? [.heading(inlines)] : []
            case .thematicBreak:
                return [.sceneBreak]
            case .codeBlock:
                let text = inlines.plainText
                return [.code(text.hasSuffix("\n") ? String(text.dropLast()) : text)]
            case .blockQuote:
                let inner = blocks()
                return inner.isEmpty ? [] : [.quote(inner)]
            case .orderedList, .unorderedList:
                var first: Int?
                if kind == .orderedList, case .listItem(let ordinal)? = children.first?.kind { first = ordinal }
                return [.list(from: kind == .orderedList ? first ?? 1 : nil, items: children.map { $0.blocks() })]
            case .tableHeaderRow, .tableRow:
                let cells = children.map(\.inlines).filter(\.hasText)
                return cells.isEmpty ? [] : [.paragraph(Array(cells.joined(separator: [.text(" | ")])))]
            case .table:
                return children.flatMap { $0.block() }
            case .paragraph:
                return inlines.isEmpty ? [] : [.paragraph(inlines)]
            default:
                return blocks()
            }
        }
    }
}

// MARK: - XML

enum XMLText {
    /// `text` for XML, as content or in an attribute in double quotes; without the control
    /// characters XML doesn't allow.
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count + 16)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "\t", "\n", "\r": result.unicodeScalars.append(scalar)
            case _ where scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF: continue
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

    static func date(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
