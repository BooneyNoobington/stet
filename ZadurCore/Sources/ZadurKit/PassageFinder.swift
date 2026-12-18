import Foundation

/// Finds a passage (e.g. text a Word comment was attached to) in today's prose, ignoring the
/// differences typography and Markdown make: straight vs. typographic quotes, dashes, ellipses,
/// emphasis marks, CriticMarkup, line breaks and runs of spaces.
public struct PassageFinder {
    /// Prose without those differences; for each character where it begins and ends in the
    /// original (UTF-16 offsets).
    struct Plain {
        private(set) var chars: [Character] = []
        private var starts: [Int] = [], ends: [Int] = []

        private static let hidden = try! NSRegularExpression(pattern: #"\{>>[^\n]*?<<\}|\{==|==\}"#)

        /// `skipMarkup` for the book's prose: CriticMarkup comments are not part of the visible
        /// text, the marks around a highlighted passage and of emphasis neither.
        init(_ text: String, skipMarkup: Bool) {
            var hidden = skipMarkup ? Self.hidden.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)[...] : []
            chars.reserveCapacity(text.utf8.count)
            starts.reserveCapacity(text.utf8.count)
            ends.reserveCapacity(text.utf8.count)
            var offset = 0
            for character in text {
                let start = offset
                offset += character.utf16.count
                while let first = hidden.first, NSMaxRange(first) <= start { hidden.removeFirst() }
                if let first = hidden.first, first.location <= start { continue }
                switch character {
                case "„", "“", "”", "»", "«": add("\"", start, offset)
                case "‚", "‘", "’", "›", "‹": add("'", start, offset)
                case "–", "—", "‑", "-":
                    if skipMarkup, chars.last == "-", ends.last == start {
                        ends[ends.count - 1] = offset  // "--" stands for a dash
                    } else {
                        add("-", start, offset)
                    }
                case "*", "_": if !skipMarkup { add(character, start, offset) }
                case "…": for _ in 0..<3 { add(".", start, offset) }
                case "\u{AD}": break  // where a word may be broken
                default:
                    if character.isWhitespace {
                        if let last = chars.last, last != " " { add(" ", start, offset) }
                    } else {
                        add(character.isUppercase ? Character(character.lowercased()) : character, start, offset)
                    }
                }
            }
        }

        private mutating func add(_ character: Character, _ start: Int, _ end: Int) {
            chars.append(character)
            starts.append(start)
            ends.append(end)
        }

        func places(of passage: ArraySlice<Character>) -> [Int] {
            guard let first = passage.first, chars.count >= passage.count else { return [] }
            return (0...(chars.count - passage.count)).filter { chars[$0] == first && chars[$0..<($0 + passage.count)] == passage }
        }

        /// The UTF-16 range of the characters from `start` up to `end`.
        func range(_ start: Int, _ end: Int) -> Range<Int> { starts[start]..<ends[end - 1] }
    }

    private var texts: [(id: String, plain: Plain)]

    /// The book's texts in their order, prepared for searching.
    public init(_ texts: [(id: String, text: String)]) {
        self.texts = texts.map { ($0.id, Plain($0.text, skipMarkup: true)) }
    }

    /// A text has changed (a comment was put into it).
    public mutating func update(_ id: String, _ text: String) {
        guard let index = texts.firstIndex(where: { $0.id == id }) else { return }
        texts[index].plain = Plain(text, skipMarkup: true)
    }

    /// Passages at least this long are told from others by themselves.
    private static let telling = 24
    /// So many characters around a shorter one must be as they were.
    private static let enoughAround = 8

    /// Where a passage is today: the text and the UTF-16 range in it. With the text around it as
    /// it was (`surroundings`), the place where most of that still is; a short passage that has
    /// none of it anywhere isn't found. Without, the first place, whole words preferred.
    public func find(_ passage: String, surroundings: Surroundings? = nil) -> (id: String, range: Range<Int>)? {
        var wanted = Plain(passage, skipMarkup: false).chars[...]
        if wanted.last == " " { wanted.removeLast() }  // (none at the start)
        let before = surroundings.map { Plain($0.before, skipMarkup: false).chars.filter { $0 != " " } } ?? []
        let after = surroundings.map { Plain($0.after, skipMarkup: false).chars.filter { $0 != " " } } ?? []
        let knowsAround = before.count + after.count >= Self.enoughAround
        guard wanted.count >= (knowsAround ? 1 : 3) else { return nil }

        var best: (id: String, range: Range<Int>, around: Int, whole: Bool)?
        for (id, plain) in texts {
            for start in plain.places(of: wanted) {
                let end = start + wanted.count
                let around = Self.common(before.reversed(), plain.chars[..<start].reversed()) + Self.common(after, plain.chars[end...])
                let whole = (start == 0 || !plain.chars[start - 1].isLetter) && (end == plain.chars.count || !plain.chars[end].isLetter)
                if let best, (best.around, best.whole ? 1 : 0) >= (around, whole ? 1 : 0) { continue }
                best = (id, plain.range(start, end), around, whole)
            }
        }
        guard let best else { return nil }
        if knowsAround, wanted.count < Self.telling, best.around < Self.enoughAround { return nil }
        return (best.id, best.range)
    }

    /// How many characters two texts have in common from their start, spaces aside.
    private static func common<A: Collection, B: Collection>(_ a: A, _ b: B) -> Int where A.Element == Character, B.Element == Character {
        var count = 0
        var other = b.lazy.filter { $0 != " " }.makeIterator()
        for character in a {
            guard other.next() == character else { break }
            count += 1
        }
        return count
    }

    /// UTF-16 range of the first occurrence of `passage` in `text`, or nil.
    public static func find(_ passage: String, in text: String) -> Range<Int>? {
        PassageFinder([("", text)]).find(passage)?.range
    }
}

/// Puts the comments of a returned Word document where their passages are today.
public struct CommentPlacement {
    /// The texts with their comments, only those that changed.
    public private(set) var texts: [(id: String, text: String)] = []
    /// The comments that are in the text now, by their place in the entry's list.
    public private(set) var placed: [Int] = []
    /// Those whose passages aren't in the book any more as they were.
    public private(set) var missing: [Int] = []
    /// Where the last one went.
    public private(set) var last: (id: String, range: Range<Int>)?

    /// `comments`: which of the entry's; `surroundings` as `FeedbackFolder.surroundings` has
    /// them; `texts`: the book's, in their order.
    public init(_ comments: [Int], of entry: FeedbackEntry, surroundings: [Surroundings?], in texts: [(id: String, text: String)]) {
        var finder = PassageFinder(texts)
        var current = Dictionary(texts.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var changed: Set<String> = []
        for index in comments {
            let comment = entry.wordComments[index]
            guard let place = finder.find(comment.anchor, surroundings: surroundings[index]), let text = current[place.id] else {
                missing.append(index)
                continue
            }
            let edit = CriticMarkup.placing(comment.text, author: comment.author, at: place.range, in: text)
            let new = (text as NSString).replacingCharacters(in: NSRange(location: edit.range.lowerBound, length: edit.range.count), with: edit.text)
            current[place.id] = new
            finder.update(place.id, new)
            changed.insert(place.id)
            placed.append(index)
            last = (place.id, edit.range.lowerBound..<(edit.range.lowerBound + edit.text.utf16.count))
        }
        self.texts = texts.compactMap { changed.contains($0.id) ? ($0.id, current[$0.id]!) : nil }
    }
}
