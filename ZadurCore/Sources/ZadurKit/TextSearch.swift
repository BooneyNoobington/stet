import Foundation

/// Plain text search for the find bar: no patterns, no whole-word rules, just the text.
public enum TextSearch {
    /// Every occurrence of `query` in `text`, as UTF-16 ranges (what the editor counts in),
    /// without overlaps. Without `caseSensitive` case doesn't matter ("mara" finds "Mara");
    /// accents always do ("Bar" doesn't find "Bär"). Composed and decomposed umlauts count as
    /// the same letter.
    public static func ranges(of query: String, in text: String, caseSensitive: Bool) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let haystack = text as NSString
        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var result: [NSRange] = []
        var start = 0
        while start < haystack.length {
            let found = haystack.range(of: query, options: options, range: NSRange(location: start, length: haystack.length - start))
            guard found.location != NSNotFound, found.length > 0 else { break }
            result.append(found)
            start = found.location + found.length
        }
        return result
    }

    /// `text` with every exact occurrence of `query` (case counts) replaced, and how many there were.
    public static func replacingAll(_ query: String, with replacement: String, in text: String) -> (text: String, count: Int) {
        let found = ranges(of: query, in: text, caseSensitive: true)
        guard !found.isEmpty else { return (text, 0) }
        let result = NSMutableString(string: text)
        for range in found.reversed() { result.replaceCharacters(in: range, with: replacement) }
        return (result as String, found.count)
    }
}

/// What a search found in the whole book, in the book's order: the find bar of both apps.
public struct BookSearch: Equatable, Sendable {
    public struct Match: Hashable, Sendable {
        public let sceneID: String
        public let range: NSRange

        public init(sceneID: String, range: NSRange) {
            self.sceneID = sceneID
            self.range = range
        }
    }

    public let query: String
    public private(set) var matches: [Match] = []
    /// The scenes searched, in order.
    private let order: [String]

    /// `texts`: every scene and book page in the book's order. Finding ignores case; only for
    /// replacing it counts (`caseSensitive`).
    public init(_ query: String, caseSensitive: Bool, in texts: [(id: String, text: String)]) {
        self.query = query
        order = texts.map(\.id)
        for (id, text) in texts {
            matches += TextSearch.ranges(of: query, in: text, caseSensitive: caseSensitive).map { Match(sceneID: id, range: $0) }
        }
    }

    /// Nothing searched.
    public init() {
        query = ""
        order = []
    }

    public var sceneCount: Int { Set(matches.map(\.sceneID)).count }

    /// The matches in one scene, as indices into `matches`.
    public func indices(in sceneID: String?) -> [Int] { matches.indices.filter { matches[$0].sceneID == sceneID } }

    /// The scene's match at or after `cursor`, else its first; nil if it has none.
    public func index(in sceneID: String?, from cursor: Int) -> Int? {
        let here = indices(in: sceneID)
        return here.first { matches[$0].range.location >= cursor } ?? here.first
    }

    /// The match after (or before) `current`, and round. Without one, the next scene's with a
    /// match, seen from `sceneID` in the book's order.
    public func index(after current: Int?, in sceneID: String?, forward: Bool) -> Int? {
        guard !matches.isEmpty else { return nil }
        if let current { return (current + (forward ? 1 : matches.count - 1)) % matches.count }
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let here = sceneID.flatMap { place[$0] } ?? -1
        return forward
            ? matches.firstIndex { place[$0.sceneID, default: 0] > here } ?? 0
            : matches.lastIndex { place[$0.sceneID, default: 0] < here } ?? matches.count - 1
    }

    /// "3 von 12", "12 Treffer", "Nicht gefunden".
    public func status(current: Int?) -> String {
        if query.isEmpty { return "" }
        if matches.isEmpty { return "Nicht gefunden" }
        if let current { return "\((current + 1).formatted()) von \(matches.count.formatted())" }
        return matches.count == 1 ? "1 Treffer" : "\(matches.count.formatted()) Treffer"
    }

    // MARK: Replacing all

    public func replaceAllQuestion(with replacement: String) -> String {
        let places = matches.count == 1 ? "einer Stelle" : "\(matches.count.formatted()) Stellen"
        let scenes = Self.inScenes(sceneCount)
        return replacement.isEmpty
            ? "„\(query)“ an \(places) in \(scenes) löschen?"
            : "„\(query)“ an \(places) in \(scenes) durch „\(replacement)“ ersetzen?"
    }

    public static let replaceAllExplanation = "Vorher sichert Zadur einen Schnappschuss: Im Verlauf jeder Szene lässt sich der alte Stand wiederherstellen."

    public static func replaced(_ count: Int, scenes: Int) -> String {
        "\(count.formatted())-mal ersetzt, in \(inScenes(scenes)). Der Stand davor ist als Schnappschuss im Verlauf."
    }

    private static func inScenes(_ count: Int) -> String { count == 1 ? "einer Szene" : "\(count.formatted()) Szenen" }
}

/// The words around a passage, for lists of finds and of unknown words: within its line, without
/// the comments in it, cut with an ellipsis.
public struct TextExcerpt: Equatable, Sendable {
    public let before: String
    public let after: String

    /// Comments, and the marks around a highlighted passage; then what's left of a comment the
    /// passage itself is in.
    private static let markup = try! NSRegularExpression(pattern: #"\{>>[^\n]*?<<\}|\{==|==\}|\{>>|<<\}"#)
    /// How far a line is read: a whole chapter may be one.
    private static let farthest = 2000

    public init(around range: NSRange, in text: NSString, reach: Int = 40) {
        let end = NSMaxRange(range)
        let line = text.lineRange(for: range)
        let from = max(line.location, range.location - Self.farthest), to = min(NSMaxRange(line), end + Self.farthest)
        let head = Self.plain(text.substring(with: NSRange(location: from, length: range.location - from))) as NSString
        let tail = Self.plain(text.substring(with: NSRange(location: end, length: to - end)).trimmingCharacters(in: .newlines)) as NSString

        if head.length > reach {
            let cut = NSRange(location: head.length - reach, length: reach)
            before = "…" + head.substring(with: reach > 0 ? head.rangeOfComposedCharacterSequences(for: cut) : cut)
        } else {
            before = head as String
        }
        if tail.length > reach {
            let cut = NSRange(location: 0, length: reach)
            after = tail.substring(with: reach > 0 ? tail.rangeOfComposedCharacterSequences(for: cut) : cut) + "…"
        } else {
            after = tail as String
        }
    }

    private static func plain(_ text: String) -> String {
        markup.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
    }
}
