import Foundation
import ZadurKit

/// What readers sent back (the Mac's Inspector ▸ Feedback): entries in the book's `feedback/`
/// folder, and their comments on the way into the text. The rules are ZadurKit's
/// (`FeedbackFolder`, `WordDocument`, `CommentPlacement`).
extension AppModel {
    private var feedbackFolder: FeedbackFolder? { book.map { FeedbackFolder(book: $0.url) } }

    func loadFeedback() { feedback = feedbackFolder?.entries() ?? [] }

    var openFeedbackCount: Int { feedback.filter { !$0.isDone }.count }

    /// Who gave feedback before, to choose from.
    var feedbackNames: [String] { Array(Set(feedback.map(\.from).filter { !$0.isEmpty })).sorted() }

    /// The newest export's mark: what feedback most likely refers to.
    var latestExportTag: String? { milestones.filter(\.isExport).max { $0.date < $1.date }?.tag }

    func milestoneLabel(_ tag: String) -> String {
        guard let milestone = milestones.first(where: { $0.tag == tag }) else { return tag }
        return "\(milestone.name) (\(milestone.date.formatted(date: .abbreviated, time: .omitted)))"
    }

    func showFeedback() {
        editor.hideKeyboard()
        loadFeedback()
        showsFeedback = true
    }

    /// An attachment's file, if it's there.
    func attachment(_ path: String) -> URL? {
        feedbackFolder?.attachment(path).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    // MARK: Entries

    /// Runs `change` on the folder unless git is at work on the book's files. Nil (and a message)
    /// if it didn't work.
    private func changeFeedback<T>(_ change: (FeedbackFolder) throws -> T) -> T? {
        guard let feedbackFolder else { return nil }
        guard !changingFiles else {
            say(Self.busyMessage, problem: true)
            return nil
        }
        defer { loadFeedback() }
        do {
            return try change(feedbackFolder)
        } catch {
            say(error.localizedDescription, problem: true)
            return nil
        }
    }

    func addFeedback(from: String, received: Date, refersTo: String?, text: String, attachments: [URL], wordComments: [WordComment] = []) -> FeedbackEntry? {
        changeFeedback {
            try $0.add(from: from.trimmingCharacters(in: .whitespacesAndNewlines), received: received, refersTo: refersTo,
                       text: text, attachments: attachments, wordComments: wordComments)
        }
    }

    func setDone(_ done: Bool, _ entry: FeedbackEntry) {
        changeFeedback { folder in
            guard var current = folder.entry(entry.id) else { return }
            current.isDone = done
            try folder.save(current)
        }
    }

    func deleteFeedback(_ entry: FeedbackEntry) {
        if changeFeedback({ try $0.delete(entry) }) != nil { feedbackPath.removeAll { $0 == entry.id } }
    }

    /// False for an entry that no version holds yet: deleting it loses it.
    func isSaved(feedback entry: FeedbackEntry) -> Bool { book?.repository.contents(of: entry.path) != nil }

    // MARK: Comments into the text

    /// Puts Word comments (by their place in the entry's list) where their passages are today:
    /// in the open scene as one edit that can be undone, in others in their files. One comment
    /// is shown where it went. Returns those whose passages aren't in the text any more; nil if
    /// nothing could be done.
    func place(_ comments: [Int], of entry: FeedbackEntry) async -> [Int]? {
        guard let book, let feedbackFolder, !changingFiles else {
            say(Self.busyMessage, problem: true)
            return nil
        }
        if comments.count > 1 { await takeSnapshot() }  // many scenes may change at once
        do {
            while true {
                await persistEditor()
                let texts = book.manifest.textIDs.compactMap { id in (try? book.readScene(id)).map { (id: id, text: $0.body) } }
                let placement = try await background {
                    CommentPlacement(comments, of: entry, surroundings: feedbackFolder.surroundings(of: entry), in: texts)
                }
                guard let last = placement.last else { return placement.missing }
                guard self.book === book, !changingFiles else {
                    say(Self.busyMessage, problem: true)
                    return nil
                }
                // Typed in the open scene while this was searching: once more, with the new text.
                if let open = editorSceneID, placement.texts.contains(where: { $0.id == open }), let before = texts.first(where: { $0.id == open }),
                   try await editor.text() != before.text { continue }
                for (id, text) in placement.texts where try await !replaceInEditor(id, with: text) {
                    var scene = try book.readScene(id)
                    scene.body = text
                    try book.writeScene(scene)
                }
                changeFeedback { try $0.markPlaced(placement.placed, of: entry) }
                if comments.count == 1 {
                    show(NSRange(location: last.range.lowerBound, length: last.range.count), in: last.id)
                } else {
                    let count = placement.placed.count, missing = placement.missing.count
                    say((count == 1 ? "1 Kommentar steht" : "\(count) Kommentare stehen") + " im Text."
                        + (missing == 0 ? "" : missing == 1 ? " Eine Stelle gibt es so nicht mehr." : " \(missing) Stellen gibt es so nicht mehr."))
                }
                return placement.missing
            }
        } catch {
            say(error.localizedDescription, problem: true)
            return nil
        }
    }

    /// Puts a text from feedback into the open scene as a comment, at the cursor or around what's
    /// selected there, and shows it. False if that didn't work.
    @discardableResult
    func insertComment(_ text: String, from author: String) async -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let id = selectedSceneID, id == editorSceneID else { return false }
        guard !changingFiles else {
            say(Self.busyMessage, problem: true)
            return false
        }
        do {
            let selected = await editor.selection(), body = try await editor.text()
            let edit = CriticMarkup.placing(clean, author: author, at: selected.location..<NSMaxRange(selected), in: body)
            let new = (body as NSString).replacingCharacters(in: NSRange(location: edit.range.lowerBound, length: edit.range.count), with: edit.text)
            guard try await replaceInEditor(id, with: new) else { return false }
            show(NSRange(location: edit.range.lowerBound, length: edit.text.utf16.count), in: id)
            return true
        } catch {
            say(error.localizedDescription, problem: true)
            return false
        }
    }

    /// A Word comment whose passage is gone goes to the cursor, with the passage it was about.
    @discardableResult
    func placeAtCursor(_ index: Int, of entry: FeedbackEntry) async -> Bool {
        let comment = entry.wordComments[index]
        let text = comment.anchor.isEmpty ? comment.text : "„\(comment.anchor)“: \(comment.text)"
        guard await insertComment(text, from: comment.author) else { return false }
        changeFeedback { try $0.markPlaced([index], of: entry) }
        return true
    }

    // MARK: Word files and versions

    /// The comments in a returned Word file.
    func wordComments(in docx: URL) async throws -> [WordComment] {
        try await background { try WordDocument.comments(in: docx).map(\.comment) }
    }

    /// The open scene as it was in the version an entry is about, to compare with today's
    /// (`sceneHistory`); nil (and a message) if it wasn't there yet.
    func versionRead(for entry: FeedbackEntry) async -> MobileBook.VersionText? {
        guard let book, let tag = entry.refersTo, let id = selectedSceneID else { return nil }
        await persistEditor()
        let versions = book.versions()
        guard let scene = try? book.readScene(id), let version = await versions.version(ofScene: id, at: tag), let text = await versions.text(of: version) else {
            say("Diese Szene gab es in der Fassung, auf die sich die Rückmeldung bezieht, noch nicht.", problem: true)
            return nil
        }
        let read = MobileBook.VersionText(version: version, text: text)
        compare(scene, with: read)
        return read
    }
}
