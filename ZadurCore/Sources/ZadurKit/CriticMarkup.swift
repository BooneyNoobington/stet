import Foundation

// The book's comments and TODOs (CriticMarkup), without git: compiled into Zadur mobile too.
// The `Book` side is in Notes.swift.

/// A comment or TODO somewhere in the book (CriticMarkup in a scene).
/// Positions are UTF-16 offsets into the scene's prose, as the editor (CodeMirror) counts them.
public struct NoteItem: Identifiable, Equatable {
    public enum Kind: Equatable { case comment, todo }

    public let sceneID: String
    public let sceneTitle: String
    public let kind: Kind
    public let author: String?
    public let text: String
    /// The highlighted passage, for `{==…==}{>>…<<}`.
    public let highlighted: String?
    /// The whole construct.
    public let from: Int
    public let to: Int

    public var id: String { "\(sceneID)@\(from)" }
}

public enum CriticMarkup {
    static let pattern = try! NSRegularExpression(pattern: #"\{==([^\n]*?)==\}\{>>([^\n]*?)<<\}|\{>>([^\n]*?)<<\}"#)

    /// All comments and TODOs in a scene's prose.
    public static func notes(in body: String, sceneID: String, sceneTitle: String) -> [NoteItem] {
        let ns = body as NSString
        return pattern.matches(in: body, range: NSRange(location: 0, length: ns.length)).map { match in
            func group(_ i: Int) -> String? {
                let range = match.range(at: i)
                return range.location == NSNotFound ? nil : ns.substring(with: range)
            }
            var text = (group(2) ?? group(3) ?? "").trimmingCharacters(in: .whitespaces)
            var kind = NoteItem.Kind.comment
            var author: String?
            if let todo = text.range(of: #"^TODO\b[:\s]*"#, options: [.regularExpression, .caseInsensitive]) {
                kind = .todo
                text = String(text[todo.upperBound...])
            } else if let at = text.range(of: #"^@[^:\n]{1,40}:\s*"#, options: .regularExpression) {
                author = String(text[at]).dropFirst().split(separator: ":").first.map { $0.trimmingCharacters(in: .whitespaces) }
                text = String(text[at.upperBound...])
            }
            return NoteItem(
                sceneID: sceneID, sceneTitle: sceneTitle, kind: kind, author: author, text: text,
                highlighted: group(1), from: match.range.location, to: match.range.location + match.range.length
            )
        }
    }

    /// The prose with one note removed; a highlighted passage stays as plain text.
    public static func removing(_ note: NoteItem, from body: String) -> String? {
        let ns = body as NSString
        guard note.to <= ns.length else { return nil }
        let range = NSRange(location: note.from, length: note.to - note.from)
        let current = ns.substring(with: range)
        guard current.hasPrefix("{") && current.hasSuffix("}") else { return nil }  // text changed meanwhile
        return ns.replacingCharacters(in: range, with: note.highlighted ?? "")
    }

    /// Whose new comments these are when the book is someone else's: the writer's name, unless it
    /// is one of the book's authors (or the book names none). Comments then begin with `@Name: `,
    /// the form for comments from someone else, so the author can tell a reader's comments apart.
    public static func commentAuthor(writer: String?, bookAuthors: [String]) -> String? {
        let name = (writer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !bookAuthors.isEmpty else { return nil }
        return bookAuthors.contains { sameName($0, name) } ? nil : name
    }

    /// "This is my book" on this device, for an author whose name isn't in `authors` (a pen name):
    /// new comments then carry no name. Kept in the book's `.local/`, which git ignores, because
    /// whose book it is depends on who writes on the device.
    public enum OwnBookMark {
        static let path = ".local/zadur-own-book"

        public static func isSet(in book: URL) -> Bool {
            FileManager.default.fileExists(atPath: book.appendingPathComponent(path).path)
        }

        public static func set(_ own: Bool, in book: URL) throws {
            let file = book.appendingPathComponent(path)
            if own {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("Auf diesem Gerät als eigenes Buch markiert: Kommentare ohne Namen.\n".utf8).write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    /// The book's authors for a sentence: "Anna", "Anna und Ben", "Anna, Ben und Cem".
    public static func authorsLine(_ authors: [String]) -> String {
        authors.count > 1 ? authors.dropLast().joined(separator: ", ") + " und " + authors.last! : authors.first ?? ""
    }

    /// "Paul Weber" and "paul" are the same person here; "Gisela" and "Paul Weber" aren't.
    public static func sameName(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .split(whereSeparator: { !$0.isLetter }).map(String.init)
        }
        let (x, y) = (words(a), words(b))
        guard !x.isEmpty, !y.isEmpty else { return false }
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        return short.allSatisfy(long.contains)
    }

    /// `{>>@Name: text<<}`, or with a highlighted passage `{==passage==}{>>@Name: text<<}`.
    public static func comment(_ text: String, author: String?, around passage: String? = nil) -> String {
        let clean = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "<<}", with: "<< }")
        // The name ends at the first colon, and is at most 40 characters long (as in the editor).
        let name = (author ?? "").replacingOccurrences(of: ":", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(40)
        let content = (name.isEmpty ? "" : "@\(name): ") + clean
        if let passage, !passage.isEmpty { return "{==\(passage)==}{>>\(content)<<}" }
        return "{>>\(content)<<}"
    }

    /// How a comment on a passage (a UTF-16 range of `body`) goes into the text: what to replace,
    /// and with what. Normally `{==passage==}{>>…<<}`. A passage over several paragraphs is
    /// highlighted in its first one, as the syntax ends with the line. Where that would tear
    /// apart another comment's passage (or it's the same: a reply) or emphasis, the comment
    /// comes right behind the passage instead.
    public static func placing(_ text: String, author: String?, at range: Range<Int>, in body: String) -> (range: Range<Int>, text: String) {
        let ns = body as NSString
        let others = pattern.matches(in: body, range: NSRange(location: 0, length: ns.length)).map { $0.range.location..<NSMaxRange($0.range) }
        let passage = firstLine(of: max(0, range.lowerBound)..<min(ns.length, max(range.lowerBound, range.upperBound)), in: ns)
        if !others.contains(where: { $0.overlaps(passage) }), let whole = withEmphasis(passage, in: ns), !whole.isEmpty {
            return (whole, comment(text, author: author, around: ns.substring(with: NSRange(location: whole.lowerBound, length: whole.count))))
        }
        var place = passage.upperBound
        while let next = others.first(where: { $0.contains(place) }) { place = next.upperBound }
        return (place..<place, comment(text, author: author))
    }

    private static func firstLine(of range: Range<Int>, in ns: NSString) -> Range<Int> {
        let blank = CharacterSet.whitespacesAndNewlines
        func isBlank(_ place: Int) -> Bool { Unicode.Scalar(ns.character(at: place)).map(blank.contains) ?? false }
        var from = range.lowerBound, to = range.upperBound
        while from < to, isBlank(from) { from += 1 }
        let end = ns.rangeOfCharacter(from: .newlines, range: NSRange(location: from, length: to - from))
        if end.location != NSNotFound { to = end.location }
        while to > from, isBlank(to - 1) { to -= 1 }
        return from..<to
    }

    /// The range with the `*` or `_` next to it that belong to one inside ("*nicht* so" for
    /// "nicht* so"); nil if it begins or ends in the middle of emphasis.
    private static func withEmphasis(_ range: Range<Int>, in ns: NSString) -> Range<Int>? {
        var from = range.lowerBound, to = range.upperBound
        for mark in ["*", "_"].map({ ($0 as NSString).character(at: 0) }) {
            var runs: [Int: Int] = [:]  // how many runs of each length
            var place = range.lowerBound
            while place < range.upperBound {
                var length = 0
                while place + length < range.upperBound, ns.character(at: place + length) == mark { length += 1 }
                if length > 0 { runs[length, default: 0] += 1 }
                place += max(length, 1)
            }
            for (length, count) in runs where count % 2 == 1 {
                func isRun(_ start: Int) -> Bool {
                    start >= 0 && start + length <= ns.length && (start..<start + length).allSatisfy { ns.character(at: $0) == mark }
                }
                if isRun(from - length) { from -= length } else if isRun(to) { to += length } else { return nil }
            }
        }
        return from..<to
    }
}
