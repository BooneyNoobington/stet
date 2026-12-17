import UIKit
import XCTest
@testable import ZadurMobile
import ZadurKit

/// The spelling check on the device: iOS's dictionaries with the Mac's rules (`SpellingRules`).
@MainActor
final class SpellingTests: XCTestCase {
    func testUnknownWordsNamesAndComments() async throws {
        let checker = SpellChecker(language: "de")
        try XCTSkipUnless(checker.hasDictionary, "iOS has no German dictionary here")
        XCTAssertTrue(checker.language.hasPrefix("de_"), checker.language)
        // Just after the simulator started, iOS is still loading its dictionaries (as on a phone
        // that was just switched on); the app looks again until it's ready.
        for _ in 0..<100 where !checker.isReady { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertTrue(checker.isReady, "iOS loaded its German dictionary")

        let text = "Lindqvist ging zum Hauss. {>>Ein Fehlr<<} Maras Boot lag still."
        let before = checker.misspellings(in: text).map(\.word)
        XCTAssertTrue(before.contains("Hauss"), "\(before)")
        XCTAssertFalse(before.contains("Fehlr"), "comments aren't checked")

        checker.setAllowed(["Mara Lindqvist"])  // a wiki name: its parts and genitive count as right
        XCTAssertEqual(checker.misspellings(in: text).map(\.word), ["Hauss"])
        let hauss = (text as NSString).range(of: "Hauss")
        XCTAssertEqual(checker.misspellings(in: text).first?.range, hauss, "UTF-16, as the editor counts")
        XCTAssertTrue(checker.guesses(for: "Hauss").contains("Haus"))
    }

    func testAllowedWordsTravelWithTheBook() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("spelling-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Sommer.crea")
        let author = try XCTUnwrap(Author(name: "Lene Test", email: "lene@example.com"))
        let book = try MobileBook.create(at: url, title: "Sommer", author: author)

        try book.updateManifest { $0.allowWord("Seehaus") }
        try book.updateManifest { $0.allowWord("Arvid") }
        XCTAssertEqual(try MobileBook(url: url).manifest.words, ["Arvid", "Seehaus"], "in manuscript.yaml, as the Mac writes it")
    }
}
