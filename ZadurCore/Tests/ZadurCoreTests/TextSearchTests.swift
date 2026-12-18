import Foundation
import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// The find bar's plain search: case only matters when replacing.
final class TextSearchTests: XCTestCase {
    private func found(_ query: String, in text: String, caseSensitive: Bool = false) -> [String] {
        TextSearch.ranges(of: query, in: text, caseSensitive: caseSensitive).map { (text as NSString).substring(with: $0) }
    }

    func testFindingIgnoresCase() {
        XCTAssertEqual(found("mara", in: "Mara sah MARA und mara."), ["Mara", "MARA", "mara"])
        XCTAssertEqual(found("Ü", in: "Über die Brücke"), ["Ü", "ü"])
    }

    func testAccentsAndUmlautsCount() {
        XCTAssertEqual(found("Bar", in: "Die Bär-Bar"), ["Bar"])
        XCTAssertEqual(found("bär", in: "Die Bär-Bar"), ["Bär"])
        // A decomposed umlaut (as some Macs write it) is the same letter.
        XCTAssertEqual(found("Grüße", in: "Viele Gru\u{0308}ße").count, 1)
    }

    func testReplacingCountsCase() {
        XCTAssertEqual(found("Mara", in: "mara Mara MARA", caseSensitive: true), ["Mara"])
        let result = TextSearch.replacingAll("Mara", with: "Lena", in: "Mara und mara und Maras Hut")
        XCTAssertEqual(result.text, "Lena und mara und Lenas Hut")
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(TextSearch.replacingAll("x", with: "y", in: "abc").count, 0)
        // A replacement that contains the search text doesn't loop.
        XCTAssertEqual(TextSearch.replacingAll("Mara", with: "Mara Kessler", in: "Mara, Mara").text, "Mara Kessler, Mara Kessler")
    }

    func testRangesAreUTF16AndDontOverlap() {
        let text = "🌊 Welle 🌊 Welle"
        let ranges = TextSearch.ranges(of: "welle", in: text, caseSensitive: false)
        XCTAssertEqual(ranges.map(\.location), [3, 12])  // 🌊 is two UTF-16 units
        XCTAssertEqual(TextSearch.ranges(of: "aa", in: "aaaaa", caseSensitive: false).count, 2)
        XCTAssertEqual(TextSearch.ranges(of: "", in: "abc", caseSensitive: false).count, 0)
        XCTAssertEqual(TextSearch.ranges(of: "abc", in: "", caseSensitive: false).count, 0)
    }

    // MARK: The whole book

    private let book = [(id: "w1", text: "Für Mara.\n"), (id: "s1", text: "Mara ging. mara blieb.\n"), (id: "s2", text: "Niemand.\n"), (id: "s3", text: "Auch Mara.\n")]

    func testSearchingTheBookInItsOrder() {
        let search = BookSearch("mara", caseSensitive: false, in: book)
        XCTAssertEqual(search.matches.map(\.sceneID), ["w1", "s1", "s1", "s3"])
        XCTAssertEqual(search.sceneCount, 3)
        XCTAssertEqual(search.indices(in: "s1"), [1, 2])
        XCTAssertEqual(search.index(in: "s1", from: 5), 2, "at or after the cursor")
        XCTAssertEqual(search.index(in: "s1", from: 20), 1, "else the scene's first")
        XCTAssertNil(search.index(in: "s2", from: 0))

        XCTAssertEqual(search.index(after: 3, in: "s3", forward: true), 0, "round")
        XCTAssertEqual(search.index(after: 0, in: "w1", forward: false), 3)
        XCTAssertEqual(search.index(after: nil, in: "s2", forward: true), 3, "from a scene without one: the next scene's")
        XCTAssertEqual(search.index(after: nil, in: "s2", forward: false), 2)
        XCTAssertEqual(search.index(after: nil, in: nil, forward: true), 0, "no scene open: the book's first")
        XCTAssertNil(BookSearch("xyz", caseSensitive: false, in: book).index(after: nil, in: "s1", forward: true))

        XCTAssertEqual(BookSearch("mara", caseSensitive: true, in: book).matches.count, 1)
        XCTAssertEqual(search.status(current: 2), "3 von 4")
        XCTAssertEqual(search.status(current: nil), "4 Treffer")
        XCTAssertEqual(BookSearch("xyz", caseSensitive: false, in: book).status(current: nil), "Nicht gefunden")
        XCTAssertEqual(BookSearch().status(current: nil), "")
        XCTAssertEqual(search.replaceAllQuestion(with: "Lena"), "„mara“ an 4 Stellen in 3 Szenen durch „Lena“ ersetzen?")
        XCTAssertEqual(BookSearch("Niemand", caseSensitive: true, in: book).replaceAllQuestion(with: ""), "„Niemand“ an einer Stelle in einer Szene löschen?")
    }

    func testExcerptsStayInTheirLine() {
        let text = "Der Bus hielt nur einmal am Tag am See, und Lene war die Einzige, die ausstieg.\nDanach 🌊 nichts." as NSString
        let lene = TextExcerpt(around: text.range(of: "Lene"), in: text, reach: 10)
        XCTAssertEqual(lene.before, "… See, und ")
        XCTAssertEqual(lene.after, " war die E…")
        let last = TextExcerpt(around: text.range(of: "nichts"), in: text)
        XCTAssertEqual(last.before, "Danach 🌊 ")
        XCTAssertEqual(last.after, ".")
        // Not through an emoji: the cut widens to the whole character.
        XCTAssertEqual(TextExcerpt(around: text.range(of: "nichts"), in: text, reach: 2).before, "…🌊 ")
        XCTAssertEqual(TextExcerpt(around: NSRange(location: 0, length: 3), in: "Der").after, "")
        // Comments aren't part of the sentence, unless the passage is in one.
        let commented = "Ein Vogel.{>>Noch ein Geräusch?<<} Lene nahm den {==Schlüssel==}{>>@Gisela: Welcher?<<} mit." as NSString
        let name = TextExcerpt(around: commented.range(of: "Lene"), in: commented)
        XCTAssertEqual(name.before, "Ein Vogel. ")
        XCTAssertEqual(name.after, " nahm den Schlüssel mit.")
        let key = TextExcerpt(around: commented.range(of: "Schlüssel"), in: commented)
        XCTAssertEqual(key.before + "|" + key.after, "Ein Vogel. Lene nahm den | mit.")
        let inside = TextExcerpt(around: commented.range(of: "Geräusch"), in: commented)
        XCTAssertEqual(inside.before, "Ein Vogel.Noch ein ")
        XCTAssertEqual(inside.after, "? Lene nahm den Schlüssel mit.")
    }
}
