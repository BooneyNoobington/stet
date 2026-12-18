import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// The spelling rules the Mac and Zadur mobile share; the dictionaries are each system's own.
final class SpellingRulesTests: XCTestCase {
    func testDictionaryForTheBooksLanguage() {
        XCTAssertEqual(SpellingRules.dictionary(for: "de", available: ["en", "de"]), "de", "the Mac's names")
        XCTAssertEqual(SpellingRules.dictionary(for: "de", available: ["en_US", "de_DE"]), "de_DE", "iOS's names")
        XCTAssertEqual(SpellingRules.dictionary(for: "de-AT", available: ["de_AT", "de_DE"]), "de_AT")
        XCTAssertEqual(SpellingRules.dictionary(for: "de-CH", available: ["de", "de_DE"]), "de")
        XCTAssertEqual(SpellingRules.dictionary(for: "fr", available: ["de_DE"]), "fr", "none: the book's own")
    }

    func testNamesCountAsRightInTheirForms() {
        let allowed = SpellingRules.allowedForms(of: ["Mara Lindqvist", "Hans", "Seehaus"])
        for word in ["Mara Lindqvist", "Mara", "Maras", "Lindqvist", "Lindqvists", "Hans", "Hansens", "Seehaus"] {
            XCTAssertTrue(allowed.contains(word), word)
        }
        XCTAssertFalse(allowed.contains("Maraens"), "-ens only after s, ß, x, z")
        XCTAssertEqual(SpellingRules.nameParts(["Mara Lindqvist", "Kapitän-Haus"]), ["Mara", "Lindqvist", "Kapitän", "Haus"])
    }

    func testCommentsAreNotChecked() {
        let text = "Ein Fehlr hier. {>>Ein Fehlr im Kommentar<<} Und Fehlr."
        let ns = text as NSString
        // A stand-in for the system's checker: every "Fehlr" from the offset on.
        let found = SpellingRules.misspellings(in: text) { start in
            ns.range(of: "Fehlr", range: NSRange(location: start, length: ns.length - start))
        }
        XCTAssertEqual(found.map(\.word), ["Fehlr", "Fehlr"])
        XCTAssertEqual(found.map(\.range.location), [4, ns.range(of: "Und Fehlr").location + 4])
    }

    func testApostropheHintInGermanBooks() {
        let text = "Gabriela's Haus und Andreas's Garten, Kaufmann's Laden. {>>Gabriela's<<}"
        let names: Set<String> = ["Gabriela", "Andreas"]
        let hints = SpellingRules.apostropheHints(in: text, language: "de_DE", names: names, allowed: [])
        XCTAssertEqual(hints.map(\.word), ["Gabriela's", "Andreas's"], "not unknown names, not in comments")
        XCTAssertEqual(hints.map(\.suggestion), ["Gabrielas", "Andreas'"])
        XCTAssertTrue(SpellingRules.apostropheHints(in: text, language: "en", names: names, allowed: []).isEmpty)
        XCTAssertEqual(SpellingRules.apostropheHints(in: text, language: "de", names: names, allowed: ["Gabriela's"]).map(\.word),
                       ["Andreas's"], "kept on purpose")
    }

    func testTheBooksWordList() {
        var manifest = Manifest(title: "Buch", authors: [], language: "de")
        XCTAssertTrue(manifest.allowWord(" Seehaus "))
        XCTAssertTrue(manifest.allowWord("Arvid"))
        XCTAssertFalse(manifest.allowWord("Arvid"), "once")
        XCTAssertFalse(manifest.allowWord("  "))
        XCTAssertEqual(manifest.words, ["Arvid", "Seehaus"])
        manifest.disallowWord("Arvid")
        manifest.disallowWord("Seehaus")
        XCTAssertNil(manifest.words, "an empty list isn't written")
    }

    /// The list of every unknown word: most frequent first, with its places, and replacing them.
    func testReviewingTheWholeBook() {
        let unknown: Set = ["hilt", "Schlüsel", "Lindqvist", "Lindqvists"]
        func check(_ text: String) -> SpellingReview.Finds {
            var found: [(range: NSRange, word: String)] = []
            (text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (text as NSString).length), options: .byWords) { word, range, _, _ in
                if let word, unknown.contains(word) { found.append((range, word)) }
            }
            let hint = (text as NSString).range(of: "Mara's")
            return .init(misspellings: found, hints: hint.location == NSNotFound ? []
                : [SpellingHint(range: hint, word: "Mara's", suggestion: "Maras", reason: "Kein Apostroph.")])
        }
        let first = "Der Bus hilt am Steg.\nMara's Schlüsel hilt nicht.\n", second = "Es hilt.\nLindqvists Boot, Lindqvist.\n"
        var review = SpellingReview([(id: "s1", text: first, finds: check(first)), (id: "w1", text: second, finds: check(second))])
        XCTAssertEqual(review.issues.map(\.word), ["hilt", "Lindqvist", "Lindqvists", "Mara's", "Schlüsel"])
        XCTAssertEqual(review.issues[0].occurrences.map(\.sceneID), ["s1", "s1", "w1"])
        XCTAssertEqual(review.issues[0].sceneIDs, ["s1", "w1"])
        XCTAssertEqual(review.issues[0].frequency, "Kommt 3-mal vor.")
        XCTAssertEqual(review.issues[0].occurrences[1].excerpt.before, "Mara's Schlüsel ")
        XCTAssertEqual(review.issues[3].suggestion, "Maras")
        XCTAssertEqual(review.issues[3].frequency, "Kommt einmal vor.")

        // One word replaced, then another further on in the same scene: its place has moved.
        let fixed = SpellingReview.replacing(check(first).ranges(of: "hilt"), in: first, with: "hielt")
        XCTAssertEqual(fixed, "Der Bus hielt am Steg.\nMara's Schlüsel hielt nicht.\n")
        review.update("s1", text: fixed, finds: check(fixed))
        XCTAssertEqual(review.issues.first { $0.word == "hilt" }?.occurrences.map(\.sceneID), ["w1"])
        let key = review.issues.first { $0.word == "Schlüsel" }!.occurrences[0].range
        XCTAssertEqual((fixed as NSString).substring(with: key), "Schlüsel")

        // Allowed: a name takes its genitive along; a hint goes only by itself.
        review.drop("Lindqvist") { $0 != "Lindqvists" }
        XCTAssertEqual(review.issues.map(\.word), ["hilt", "Mara's", "Schlüsel"])
        review.drop("Mara's") { _ in true }
        XCTAssertEqual(review.issues.map(\.word), ["hilt", "Schlüsel"])
    }
}
