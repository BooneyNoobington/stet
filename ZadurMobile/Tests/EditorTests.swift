import XCTest
@testable import ZadurMobile
import ZadurKit

/// The Mac's writing pane in the app: it must give back exactly the text it was given, since
/// that text goes into the book's versions (the plain editor before it lost a final line break).
@MainActor
final class EditorTests: XCTestCase {
    func testTheTextComesBackExactly() async throws {
        XCTAssertNotNil(WebEditor.directory, "The build copies editor/dist into the app")
        let editor = WebEditor()
        let texts = [
            "Der Bus hielt *nur einmal* am Tag, und **Lene** stieg aus.\n\n> Für Lene, die *Kapitänin*.\n\n* * *\n\nIm Schilf.{>>Ein Vogel?<<} {==Hier==}{>>TODO: Name<<}\n",
            "Ohne Zeilenumbruch am Ende",
            "Zwei Umbrüche am Ende\n\n",
            "",
            "»Anführungszeichen«, „deutsche“ und “englische” – auch … Gedankenstriche\u{00A0}und Emoji 🌧️\n",
        ]
        for text in texts {
            try await within(seconds: 10) { try await editor.load(text) }
            let back = try await within(seconds: 10) { try await editor.text() }
            XCTAssertEqual(back, text)
        }
    }

    /// The name under the cursor and a selected name reach the app, for the wiki button above
    /// the keyboard.
    func testTheWikiNameAtTheCursor() async throws {
        let editor = WebEditor()
        await editor.setWikiTerms([["name": "Mara", "id": "Mara", "title": "Mara Kessler", "kind": "character",
                                    "facts": [[String]](), "summary": "", "notMeant": [String]()]])
        try await within(seconds: 10) { try await editor.load("Der Bus hielt. Maras Koffer stand am Steg.\n") }
        await editor.select(from: 17, to: 17)
        try await waitFor { editor.wikiAtCursor == WebEditor.WikiName(id: "Mara", title: "Mara Kessler") }
        await editor.select(from: 21, to: 27)
        try await waitFor { editor.wikiAtCursor == nil && editor.selectionForWiki == "Koffer" }
    }

    /// The comment button: a comment, with the reader's name in someone else's book; held, a TODO.
    func testCommentsAndTodos() async throws {
        let editor = WebEditor()
        try await within(seconds: 10) { try await editor.load("Am See.") }
        await editor.select(from: 7, to: 7)
        editor.format(.comment)
        try await waitFor(text: "Am See.{>><<}", in: editor)

        try await within(seconds: 10) { try await editor.load("Am See.") }
        await editor.setCommentAuthor("Gisela")
        await editor.select(from: 3, to: 6)
        editor.format(.comment)
        try await waitFor(text: "Am {==See==}{>>@Gisela: <<}.", in: editor)

        try await within(seconds: 10) { try await editor.load("Am See.") }
        await editor.select(from: 7, to: 7)
        editor.insertTodo()
        try await waitFor(text: "Am See.{>>TODO: <<}", in: editor)

        try await editor.replaceRange(from: 7, to: 19, with: "")
        try await waitFor(text: "Am See.", in: editor)
        await editor.setCommentAuthor(nil)
    }

    private func waitFor(text: String, in editor: WebEditor) async throws {
        var last = ""
        for _ in 0..<100 {
            last = try await editor.text()
            if last == text { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(last, text)
    }

    private func waitFor(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition())
    }

    /// Fails instead of waiting for ever if the page never answers.
    private func within<T: Sendable>(seconds: Double, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw CancellationError()
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}
