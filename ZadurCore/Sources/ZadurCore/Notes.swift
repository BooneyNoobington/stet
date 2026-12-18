import Foundation

extension Book {
    /// All comments and TODOs, in reading order, those in the book's pages too.
    public func notes() -> [NoteItem] {
        manifest.textIDs.flatMap { id -> [NoteItem] in
            guard let scene = try? readScene(id) else { return [] }
            return CriticMarkup.notes(in: scene.body, sceneID: id, sceneTitle: scene.displayTitle)
        }
    }

    /// Who writes on this Mac: git's `user.name` (the book's, else the global one), as in versions.
    public func writerName() async -> String? {
        guard let result = try? await git.run(["config", "user.name"], allowedStatus: [0, 1]), result.status == 0 else { return nil }
        let name = result.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The writer's name when it isn't one of the book's authors (nil in one's own book): git's
    /// `user.name`, else `fallback` (the Mac passes the account's full name). New comments carry
    /// it unless this device marks the book as the writer's own (`CriticMarkup.OwnBookMark`).
    public func readerName(fallback: String? = nil) async -> String? {
        CriticMarkup.commentAuthor(writer: await writerName() ?? fallback, bookAuthors: manifest.authors)
    }

    /// Removes a note from its scene file (for scenes not open in the editor).
    public func removeNote(_ note: NoteItem) throws {
        var scene = try readScene(note.sceneID)
        guard let body = CriticMarkup.removing(note, from: scene.body) else { return }
        scene.body = body
        try writeScene(scene)
    }
}
