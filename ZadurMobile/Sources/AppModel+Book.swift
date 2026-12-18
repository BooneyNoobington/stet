import Foundation
import ZadurKit

// What concerns the whole book: its details (title, authors, licence …), its pages outside the
// story, and changes to the text of every scene at once.
extension AppModel {
    // MARK: Book details (the Mac's Inspector ▸ Details ▸ Buch)

    func readBookDetails() -> BookDetails? { book.map { BookDetails($0.manifest) } }

    /// Writes what the writer changed since `original`; false while git works on the book (the
    /// sheet tries again when it's done).
    func saveBookDetails(_ draft: BookDetails, since original: BookDetails) -> Bool {
        guard draft != original else { return true }
        guard let book, !busy else { return false }
        let before = book.manifest
        changeStructure { try $0.updateManifest { draft.apply(to: &$0, since: original) } }
        let now = book.manifest
        if now.language != before.language || now.quotes != before.quotes { bookLanguageChanged() }
        if now.authors != before.authors { pushCommentAuthor() }
        if now.quoteStyle != before.quoteStyle { Task { await offerQuoteConversion(afterChange: true) } }
        return true
    }

    /// The open book as the shelf shows it, with its cover.
    var shelfBook: LocalBook? { book.map { LocalBook(url: $0.url) } }

    /// Makes `image` (a file from Photos or Files) the open book's cover; nil takes it away.
    func setOpenBookCover(_ image: URL?) async {
        guard let book else { return }
        await perform("Titelbild", keepsText: true) {
            let old = CoverFile.url(in: book.url, manifest: book.manifest)
            if let image {
                let url = book.url
                let path = try await background { try CoverFile.write(image, into: url, replacing: old) }
                try book.updateManifest { $0.cover = path }
            } else {
                if let old { try FileManager.default.removeItem(at: old) }
                try book.updateManifest { $0.cover = nil }
            }
        }
    }

    // MARK: Book pages

    /// Adds a dedication, motto, foreword … and opens it.
    func addPage(_ kind: PageKind) {
        var added: String?
        changeStructure { added = try $0.addPage(kind).id }
        if let added { selectedSceneID = added }
    }

    /// Makes a scene of the story (or one not placed yet) a book page.
    func makePage(_ sceneID: String, kind: PageKind) {
        changeStructure { try $0.updateManifest { $0.insertPage(BookPage(kind, sceneID: sceneID)) } }
    }

    func movePage(_ sceneID: String, by offset: Int) {
        changeStructure { try $0.updateManifest { $0.movePage(sceneID, by: offset) } }
    }

    func setPageKind(_ kind: PageKind, of sceneID: String) {
        changeStructure { try $0.updateManifest { $0.setPageKind(kind, of: sceneID) } }
    }

    // MARK: Every text at once

    /// Counts the marks that aren't in the book's style yet and asks before changing them.
    func offerQuoteConversion(afterChange: Bool = false) async {
        await persistEditor()
        guard let book else { return }
        let style = book.manifest.quoteStyle
        let texts = book.textOrder.compactMap { try? book.readScene($0).body }
        quoteConversion = QuoteConversion(style: style, texts: texts, afterChange: afterChange)
        if quoteConversion == nil, !afterChange { say(QuoteConversion.nothingToDo(style)) }
    }

    /// Turns every quotation mark in the book into the book's style.
    func convertQuotes() async {
        quoteConversion = nil
        guard let style = book?.manifest.quoteStyle else { return }
        guard let result = await changeEveryText({ QuoteConversion.converted($1, to: style) }) else { return }
        say(QuoteConversion.done(marks: result.places, scenes: result.scenes))
    }

    /// Changes the text of every scene and book page (`change` gives the new text and in how many
    /// places it differs). The state before is kept as a snapshot, so each scene's Verlauf can
    /// bring it back; in the open scene it's one edit that can be undone. Nil if git is busy.
    func changeEveryText(_ change: (_ sceneID: String, _ text: String) -> (text: String, count: Int)) async -> (places: Int, scenes: Int)? {
        guard let book, !busy else {
            if book != nil { say(Self.busyMessage, problem: true) }
            return nil
        }
        await takeSnapshot()  // writes what's typed to disk first
        var places = 0, scenes = 0, changed = Set<String>()
        for id in book.textOrder {
            guard var scene = try? book.readScene(id) else { continue }
            let (text, count) = change(id, scene.body)
            guard count > 0 else { continue }
            do {
                if try await !replaceInEditor(id, with: text) {
                    scene.body = text
                    try book.writeScene(scene)
                }
                places += count
                scenes += 1
                changed.insert(id)
            } catch {
                say("Eine Szene konnte nicht geändert werden: \(error.localizedDescription)", problem: true)
            }
        }
        refreshContents(reading: changed)
        return (places, scenes)
    }
}
