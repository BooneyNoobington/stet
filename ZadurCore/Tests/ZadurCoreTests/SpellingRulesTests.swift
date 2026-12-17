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
}
