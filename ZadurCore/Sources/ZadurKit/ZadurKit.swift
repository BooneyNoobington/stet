import Foundation

/// Short random identifiers for scenes, chapters and parts (`7f3a9c`).
/// They never change, so file names and history stay stable when things are renamed or moved.
public enum ZadurID {
    private static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    public static func make(prefix: String = "", avoiding existing: Set<String> = []) -> String {
        while true {
            let id = prefix + String((0..<6).map { _ in alphabet.randomElement()! })
            if !existing.contains(id) { return id }
        }
    }
}

/// Word counts and comment stripping (CriticMarkup comments don't count as words).
public enum TextStats {
    private static let comment = try! NSRegularExpression(pattern: #"\{>>[^\n]*?<<\}"#)
    private static let highlightDelimiters = try! NSRegularExpression(pattern: #"\{==|==\}"#)

    public static func stripComments(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let withoutComments = comment.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        let range2 = NSRange(withoutComments.startIndex..., in: withoutComments)
        return highlightDelimiters.stringByReplacingMatches(in: withoutComments, range: range2, withTemplate: "")
    }

    public static func words(in text: String) -> Int {
        let prose = stripComments(text)
        var count = 0
        prose.enumerateSubstrings(in: prose.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    /// The first few words of a text, for scenes without a title.
    public static func opening(of text: String, words limit: Int = 7) -> String {
        let prose = stripComments(text)
        var words: [String] = []
        prose.enumerateSubstrings(in: prose.startIndex..., options: .byWords) { word, _, _, stop in
            if let word { words.append(word) }
            if words.count >= limit { stop = true }
        }
        guard !words.isEmpty else { return "" }
        return words.joined(separator: " ") + "…"
    }
}

/// Safety copies of unsaved work (Crea spec §9.6): commits no branch points to, one ref per
/// device. Shared by the Mac and Zadur mobile, so both write them alike.
public enum Snapshots {
    public static func ref(device: String) -> String { "refs/crea/snapshots/\(device)" }
    /// Any first line will do; the trailer names the device.
    public static func message(device: String) -> String { "Schnappschuss\n\nCrea-Snapshot: \(device)\n" }
}

/// File and branch names from a title, used for experiments, milestones and wiki entries.
public enum Slug {
    /// A branch-name-safe slug that keeps umlauts and case: "Kapitel 3 aus Maras Sicht" → "Kapitel-3-aus-Maras-Sicht".
    public static func make(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "~^:?*[]\\@{}/.\"'`!$&()<>|;,#%")
            .union(.controlCharacters).union(.illegalCharacters)
        let words = name.precomposedStringWithCanonicalMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .map { String(String.UnicodeScalarView($0.unicodeScalars.filter { !forbidden.contains($0) })) }
            .filter { !$0.isEmpty }
        var slug = words.joined(separator: "-")
        while slug.contains("--") { slug = slug.replacingOccurrences(of: "--", with: "-") }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "experiment" : slug
    }
}
