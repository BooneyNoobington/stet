import Foundation

/// Reads the comments of a Word document (.docx), as a reader sends it back: from Word,
/// LibreOffice, Pages or Google Docs. A .docx is a ZIP with XML in it, so this needs neither
/// Word nor Pandoc and runs in both apps.
///
/// The passages are given as the writer's own text has them: what the reader struck out with
/// tracked changes is still in them, what the reader typed isn't.
public enum WordDocument {
    public enum Problem: Error, LocalizedError, Equatable {
        case notWord(String)
        case oldOrLocked(String)
        case damaged(String)

        public var errorDescription: String? {
            switch self {
            case .notWord(let name): "„\(name)“ ist keine Word-Datei (.docx)."
            case .oldOrLocked(let name): "„\(name)“ ist im alten Word-Format (.doc) oder mit einem Passwort geschützt. Bitte als .docx ohne Passwort sichern lassen."
            case .damaged(let name): "Die Word-Datei „\(name)“ ist beschädigt."
            }
        }
    }

    /// A comment, and the text around its passage: which "Bus" of many it's about.
    public struct Found: Equatable {
        public var comment: WordComment
        public var before: String
        public var after: String
    }

    /// The comments in the order of the text; those whose place isn't in the text (in a
    /// footnote, say) come last, without a passage.
    public static func comments(in docx: URL) throws -> [Found] {
        let name = docx.lastPathComponent
        let reader: ZipArchive.Reader
        do {
            reader = try ZipArchive.Reader(docx)
        } catch is ZipCheck.Problem {
            let start = (try? FileHandle(forReadingFrom: docx).read(upToCount: 4)) ?? Data()
            throw start == Data([0xD0, 0xCF, 0x11, 0xE0]) ? Problem.oldOrLocked(name) : Problem.notWord(name)
        }
        func part(_ path: String) throws -> Data? {
            do { return try reader.contents(of: path, atMost: maxPartSize) } catch { throw Problem.damaged(name) }
        }
        func parse<Delegate: NSObject & XMLParserDelegate>(_ data: Data, _ delegate: Delegate) throws -> Delegate {
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.delegate = delegate
            guard parser.parse() else { throw Problem.damaged(name) }
            return delegate
        }

        // Where the text and its comments are is written down in the file; usually it's
        // word/document.xml and word/comments.xml.
        func related(to path: String, _ kind: String) throws -> String? {
            let folder = (path as NSString).deletingLastPathComponent, file = (path as NSString).lastPathComponent
            guard let data = try part((folder.isEmpty ? "" : folder + "/") + "_rels/\(file).rels") else { return nil }
            guard let target = try parse(data, Relationships()).targets[kind] else { return nil }
            return resolve(target, in: folder)
        }
        let textPath = try related(to: "", "officeDocument") ?? "word/document.xml"
        guard let textData = try part(textPath) else { throw Problem.notWord(name) }
        guard let commentsData = try part(try related(to: textPath, "comments") ?? "word/comments.xml") else { return [] }
        let comments = try parse(commentsData, Comments()).comments
        guard !comments.isEmpty else { return [] }
        return try parse(textData, Text()).place(comments)
    }

    /// Far more than any novel; a ZIP can claim and hold much more.
    private static let maxPartSize: UInt64 = 256 << 20

    private static func resolve(_ target: String, in folder: String) -> String {
        var parts = target.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for part in target.split(separator: "/") {
            switch part {
            case ".": break
            case "..": _ = parts.popLast()
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    // MARK: The XML

    /// Refuses files that define their own entities: no Word document does, and they can blow
    /// up to any size.
    private class PartReader: NSObject, XMLParserDelegate {
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { parser.abortParsing() }
        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { parser.abortParsing() }

        /// Word's own elements, in either edition of the format; DrawingML has a `t` as well.
        static func isWord(_ namespace: String?) -> Bool { namespace?.contains("/wordprocessingml/") == true }

        /// An attribute, whatever the file calls Word's namespace (`w:id`).
        static func value(_ name: String, in attributes: [String: String]) -> String? {
            attributes["w:" + name] ?? attributes.first { $0.key == name || $0.key.hasSuffix(":" + name) }?.value
        }
    }

    private final class Relationships: PartReader {
        /// By the last part of the relationship's type: "officeDocument", "comments".
        var targets: [String: String] = [:]

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            guard element == "Relationship", let type = attributes["Type"], let target = attributes["Target"], attributes["TargetMode"] != "External" else { return }
            let kind = String(type.split(separator: "/").last ?? "")
            if targets[kind] == nil { targets[kind] = target }
        }
    }

    private struct RawComment {
        let id: String
        let author: String
        var text = ""
    }

    /// word/comments.xml: each comment as it reads now (with its own tracked changes accepted).
    private final class Comments: PartReader {
        var comments: [RawComment] = []
        private var collects = false

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            guard Self.isWord(namespaceURI) else { return }
            switch element {
            case "comment":
                comments.append(RawComment(id: Self.value("id", in: attributes) ?? "", author: Self.value("author", in: attributes) ?? ""))
            case "t": collects = true
            case "tab", "br", "cr", "p": add(" ")
            case "noBreakHyphen": add("-")
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element == "t" { collects = false }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { if collects { add(string) } }

        private func add(_ string: String) {
            if !comments.isEmpty { comments[comments.count - 1].text += string }
        }
    }

    /// word/document.xml: the writer's text, and where each comment begins and ends in it.
    private final class Text: PartReader {
        /// A line per paragraph; places in it are UTF-8 offsets, which appending doesn't change.
        private var text = ""
        private var starts: [String: Int] = [:], ends: [String: Int] = [:], marks: [String: Int] = [:]
        private var collects = false
        private var runs = 0
        /// How many elements deep we are in what isn't the writer's text.
        private var skipping = 0

        /// Typed or moved here by the reader, or a second version of the same for older programs.
        private static func isLeftOut(_ element: String, _ namespace: String?) -> Bool {
            switch element {
            case "ins", "moveTo": isWord(namespace)
            case "Fallback": namespace?.contains("/markup-compatibility/") == true
            default: false
            }
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if Self.isLeftOut(element, namespaceURI) { skipping += 1 }
            guard Self.isWord(namespaceURI) else { return }
            switch element {
            case "r": runs += 1
            case "t", "delText": collects = skipping == 0
            case "tab", "br", "cr": if runs > 0 { add(" ") }  // a `tab` outside a run is a tab stop
            case "noBreakHyphen": add("-")
            case "commentRangeStart": note(attributes, in: &starts)
            case "commentRangeEnd": note(attributes, in: &ends)
            case "commentReference": note(attributes, in: &marks)
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if Self.isLeftOut(element, namespaceURI) { skipping -= 1 }
            guard Self.isWord(namespaceURI) else { return }
            switch element {
            case "r": runs -= 1
            case "t", "delText": collects = false
            case "p": text += "\n"
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { if collects { text += string } }

        private func add(_ string: String) { if skipping == 0 { text += string } }

        private func note(_ attributes: [String: String], in places: inout [String: Int]) {
            guard let id = Self.value("id", in: attributes), places[id] == nil else { return }
            places[id] = text.utf8.count
        }

        private func slice(_ from: Int, _ to: Int) -> Substring {
            text[text.utf8.index(text.startIndex, offsetBy: from)..<text.utf8.index(text.startIndex, offsetBy: to)]
        }

        func place(_ comments: [RawComment]) -> [Found] {
            let end = text.utf8.count
            var found: [(place: Int, comment: Found)] = []
            for raw in comments {
                let words = WordDocument.oneLine(raw.text)
                guard !words.isEmpty else { continue }
                var comment = WordComment(author: WordDocument.oneLine(raw.author), text: words, anchor: "")
                guard let start = starts[raw.id] ?? marks[raw.id] else {
                    found.append((Int.max, Found(comment: comment, before: "", after: "")))
                    continue
                }
                var from = start, to = max(start, ends[raw.id] ?? marks[raw.id] ?? start)
                if slice(from, to).allSatisfy(\.isWhitespace) {
                    // A comment at a point, as LibreOffice makes them when nothing is selected:
                    // the words before it are its passage, at a paragraph's start those after it.
                    (from, to) = wordsAround(to)
                }
                comment.anchor = WordDocument.oneLine(String(slice(from, to)))
                found.append((start, Found(comment: comment, before: String(slice(0, from).suffix(WordDocument.contextLength)),
                                           after: String(slice(to, end).prefix(WordDocument.contextLength)))))
            }
            return found.enumerated().sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }.map(\.element.comment)
        }

        private static let wordsAtAPoint = 4

        private func wordsAround(_ point: Int) -> (from: Int, to: Int) {
            let before = slice(0, point).suffix(while: { !$0.isNewline })
            var start = before.endIndex, count = 0, inWord = false
            while start > before.startIndex {
                let previous = before.index(before: start)
                if before[previous].isWhitespace {
                    if inWord { count += 1 }
                    if count == Self.wordsAtAPoint { break }
                    inWord = false
                } else {
                    inWord = true
                }
                start = previous
            }
            if before[start...].contains(where: { !$0.isWhitespace }) {
                return (text.utf8.distance(from: text.startIndex, to: start), point)
            }
            let after = slice(point, text.utf8.count).prefix(while: { !$0.isNewline })
            let words = after.split(whereSeparator: \.isWhitespace).prefix(Self.wordsAtAPoint)
            guard let first = words.first, let last = words.last else { return (point, point) }
            return (text.utf8.distance(from: text.startIndex, to: first.startIndex), text.utf8.distance(from: text.startIndex, to: last.endIndex))
        }
    }

    /// How much text around a passage tells it from others like it.
    static let contextLength = 120

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

private extension Substring {
    /// The longest end of which every character passes.
    func suffix(while passes: (Character) -> Bool) -> Substring {
        var start = endIndex
        while start > startIndex, passes(self[index(before: start)]) { start = index(before: start) }
        return self[start...]
    }
}
