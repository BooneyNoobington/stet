import Foundation

/// A word the dictionary doesn't know (or a hint), everywhere it occurs in the book.
public struct SpellingIssue: Identifiable, Equatable, Sendable {
    public struct Occurrence: Identifiable, Equatable, Sendable {
        public let sceneID: String
        public let range: NSRange
        /// The line around it.
        public let excerpt: TextExcerpt
        public var id: String { "\(sceneID)-\(range.location)" }
    }

    public let word: String
    public internal(set) var occurrences: [Occurrence]
    /// For hints: the replacement and why.
    public let suggestion: String?
    public let reason: String?
    public var id: String { word }

    public var sceneIDs: Set<String> { Set(occurrences.map(\.sceneID)) }

    /// "Kommt einmal vor."
    public var frequency: String { occurrences.count == 1 ? "Kommt einmal vor." : "Kommt \(occurrences.count)-mal vor." }

    public static func replaced(_ word: String, with replacement: String, count: Int) -> String {
        "„\(word)“ an \(count) \(count == 1 ? "Stelle" : "Stellen") durch „\(replacement)“ ersetzt"
    }
}

/// Every unknown word of a book: the Mac's spelling window and the iPad's list. It keeps what
/// was found for each scene, so a scene that changes is simply checked again.
public struct SpellingReview: Equatable, Sendable {
    /// What the check finds in one text.
    public struct Finds {
        public let misspellings: [(range: NSRange, word: String)]
        public let hints: [SpellingHint]

        public init(misspellings: [(range: NSRange, word: String)], hints: [SpellingHint]) {
            self.misspellings = misspellings
            self.hints = hints
        }

        /// Where a word is.
        public func ranges(of word: String) -> [NSRange] {
            misspellings.filter { $0.word == word }.map(\.range) + hints.filter { $0.word == word }.map(\.range)
        }
    }

    private struct Find: Equatable, Sendable {
        let word: String
        let occurrence: SpellingIssue.Occurrence
        let suggestion: String?
        let reason: String?
    }

    /// The scenes in the book's order, and what was found in each.
    private var order: [String] = []
    private var finds: [String: [Find]] = [:]
    /// The words, most frequent first.
    public private(set) var issues: [SpellingIssue] = []

    public init() {}

    /// A whole book, checked: every scene and book page in the book's order.
    public init(_ scenes: [(id: String, text: String, finds: Finds)]) {
        order = scenes.map(\.id)
        for scene in scenes { set(scene.finds, of: scene.id, text: scene.text) }
        collect()
    }

    /// A scene that changed, checked again.
    public mutating func update(_ sceneID: String, text: String, finds: Finds) {
        if !order.contains(sceneID) { order.append(sceneID) }
        set(finds, of: sceneID, text: text)
        collect()
    }

    /// The word counts as right now, or isn't anywhere any more. So may others: a name's
    /// genitive with the name (`isUnknown` asks the dictionary about each word left).
    public mutating func drop(_ word: String, isUnknown: (String) -> Bool) {
        let others = Set(issues.filter { $0.word != word && $0.reason == nil && !isUnknown($0.word) }.map(\.word))
        for id in order { finds[id]?.removeAll { $0.word == word || others.contains($0.word) } }
        collect()
    }

    private mutating func set(_ found: Finds, of sceneID: String, text: String) {
        let text = text as NSString
        func occurrence(_ range: NSRange) -> SpellingIssue.Occurrence {
            SpellingIssue.Occurrence(sceneID: sceneID, range: range, excerpt: TextExcerpt(around: range, in: text))
        }
        finds[sceneID] = (found.misspellings.map { Find(word: $0.word, occurrence: occurrence($0.range), suggestion: nil, reason: nil) }
            + found.hints.map { Find(word: $0.word, occurrence: occurrence($0.range), suggestion: $0.suggestion, reason: $0.reason) })
            .sorted { $0.occurrence.range.location < $1.occurrence.range.location }
    }

    private mutating func collect() {
        var words: [String: SpellingIssue] = [:]
        for find in order.flatMap({ finds[$0] ?? [] }) {
            words[find.word, default: SpellingIssue(word: find.word, occurrences: [], suggestion: find.suggestion, reason: find.reason)]
                .occurrences.append(find.occurrence)
        }
        issues = words.values.sorted {
            $0.occurrences.count != $1.occurrences.count
                ? $0.occurrences.count > $1.occurrences.count
                : $0.word.localizedCaseInsensitiveCompare($1.word) == .orderedAscending
        }
    }

    /// A text with these ranges replaced.
    public static func replacing(_ ranges: [NSRange], in text: String, with replacement: String) -> String {
        let result = NSMutableString(string: text)
        for range in ranges.sorted(by: { $0.location > $1.location }) { result.replaceCharacters(in: range, with: replacement) }
        return result as String
    }
}
