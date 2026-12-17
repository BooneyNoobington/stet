import Foundation

/// What both apps' spelling check agrees on (DESIGN.md §7); the dictionaries are the system's:
/// `NSSpellChecker` on the Mac, `UITextChecker` on iPad and iPhone.
public enum SpellingRules {
    /// The installed dictionary for a book's language ("de" → "de", "de-AT" → "de_AT" or "de"),
    /// out of the ones the system has.
    public static func dictionary(for language: String, available: [String]) -> String {
        let wanted = language.replacingOccurrences(of: "-", with: "_")
        if available.contains(wanted) { return wanted }
        let base = wanted.split(separator: "_").first.map(String.init) ?? wanted
        return available.first { $0 == base } ?? available.first { $0.hasPrefix(base + "_") } ?? base
    }

    /// Words that count as right, from the book's words and the wiki's names: names also in their
    /// parts and with genitive s ("Maras"), and with -ens for names on s, ß, x, z.
    public static func allowedForms(of words: [String]) -> Set<String> {
        var allowed = Set<String>()
        for entry in words {
            allowed.insert(entry)
            for part in parts(of: entry) {
                allowed.insert(part)
                allowed.insert(part + "s")
                if let last = part.last, "sßxzSXZ".contains(last) { allowed.insert(part + "ens") }
            }
        }
        return allowed
    }

    /// Single words of names and the book's words: the bases the apostrophe hint looks at.
    public static func nameParts(_ names: [String]) -> Set<String> {
        Set(names.flatMap(parts(of:)))
    }

    private static func parts(of entry: String) -> [String] {
        entry.components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
    }

    private static let comment = try! NSRegularExpression(pattern: #"\{>>.*?<<\}"#, options: [.dotMatchesLineSeparators])

    /// Comments (`{>>…<<}`, often from others): not checked.
    public static func commentRanges(in text: String) -> [NSRange] {
        comment.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
    }

    /// Misspelled words with their UTF-16 ranges, comments left out. `next` is the system's
    /// checker: the next misspelled range from an offset on, `NSNotFound` if there is none.
    public static func misspellings(in text: String, next: (Int) -> NSRange) -> [(range: NSRange, word: String)] {
        let ns = text as NSString
        let comments = commentRanges(in: text)
        var result: [(NSRange, String)] = []
        var start = 0
        while start < ns.length {
            let range = next(start)
            guard range.location != NSNotFound, range.length > 0, range.location >= start else { break }
            if !comments.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                result.append((range, ns.substring(with: range)))
            }
            start = range.location + range.length
        }
        return result
    }

    private static let possessive = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])(\p{L}[\p{L}\p{N}]*)(['’])s(?![\p{L}\p{N}])"#)

    /// German books only: a known name with an English-style possessive ("Gabriela's" → "Gabrielas",
    /// "Andreas's" → "Andreas’"). "Andrea's" stays if there is also an Andreas: that apostrophe is
    /// the accepted way to make clear which name is meant.
    public static func apostropheHints(in text: String, language: String, names: Set<String>, allowed: Set<String>) -> [SpellingHint] {
        guard language.hasPrefix("de") else { return [] }
        let ns = text as NSString
        let comments = commentRanges(in: text)
        return possessive.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let word = ns.substring(with: match.range)
            let base = ns.substring(with: match.range(at: 1))
            let apostrophe = ns.substring(with: match.range(at: 2))
            guard names.contains(base), !names.contains(base + "s"), !allowed.contains(word),
                  !comments.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
            else { return nil }
            if let last = base.last, "sßxzSXZ".contains(last) {
                return SpellingHint(range: match.range, word: word, suggestion: base + apostrophe,
                                    reason: "Bei Namen auf s, ß, x oder z steht im Genitiv nur der Apostroph.")
            }
            return SpellingHint(range: match.range, word: word, suggestion: base + "s",
                                reason: "Im Deutschen steht beim Genitiv kein Apostroph.")
        }
    }
}

/// Not a spelling mistake, a usage one: the English-style possessive apostrophe in German.
public struct SpellingHint: Equatable, Sendable {
    public let range: NSRange
    public let word: String
    public let suggestion: String
    public let reason: String

    public init(range: NSRange, word: String, suggestion: String, reason: String) {
        self.range = range
        self.word = word
        self.suggestion = suggestion
        self.reason = reason
    }
}

extension Manifest {
    /// Into the book's word list (sorted, once); false if it was there or is empty.
    @discardableResult
    public mutating func allowWord(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !(words ?? []).contains(trimmed) else { return false }
        words = Manifest.sortedWords((words ?? []) + [trimmed])
        return true
    }

    public mutating func disallowWord(_ word: String) {
        let rest = (words ?? []).filter { $0 != word }
        words = rest.isEmpty ? nil : rest
    }
}
