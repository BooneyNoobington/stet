import AppKit
import ZadurCore

/// Comments/TODOs across the book, and the feedback inbox.
extension BookSession {
    // MARK: - Notes

    func loadNotes() async {
        await persist()
        notes = book.notes()
    }

    /// Tells the editor whose comments new ones are: in someone else's book, the writer's.
    func pushCommentAuthor() async {
        readerName = await book.readerName(fallback: NSFullUserName())
        markedOwnBook = CriticMarkup.OwnBookMark.isSet(in: book.url)
        await editor.setCommentAuthor(commentAuthor)
    }

    /// "It's my book" (written under another name) on this Mac, or not any more.
    func setOwnBook(_ own: Bool) async {
        do {
            try CriticMarkup.OwnBookMark.set(own, in: book.url)
        } catch {
            errorMessage = error.localizedDescription
        }
        await pushCommentAuthor()
    }

    func jump(to note: NoteItem) async {
        await select(note.sceneID)
        await editor.select(from: note.from, to: note.to)
    }

    /// Removes a comment or TODO from the text ("erledigt"); a highlighted passage stays.
    func resolve(_ note: NoteItem) async {
        await persist()
        do {
            if note.sceneID == selectedSceneID {
                guard let body = currentScene?.body, CriticMarkup.removing(note, from: body) != nil else {
                    await loadNotes()
                    return
                }
                try await editor.replaceRange(from: note.from, to: note.to, with: note.highlighted ?? "")
            } else {
                try book.removeNote(note)
                hasChangesSinceVersion = true
                reloadSceneInfo()
            }
            try? await Task.sleep(for: .milliseconds(100))
            await loadNotes()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Feedback

    func loadFeedback() {
        feedback = book.feedbackEntries()
    }

    var feedbackNames: [String] {
        Array(Set(feedback.map(\.from).filter { !$0.isEmpty })).sorted()
    }

    /// The newest export mark: what feedback most likely refers to.
    var latestExportTag: String? {
        milestones.filter(\.isExport).max { $0.date < $1.date }?.tag
    }

    @discardableResult
    func addFeedback(from: String, received: Date, refersTo: String?, text: String, attachments: [URL],
                     wordComments: [WordComment] = []) -> FeedbackEntry? {
        do {
            let entry = try book.addFeedback(from: from, received: received, refersTo: refersTo, text: text,
                                             attachments: attachments, wordComments: wordComments)
            hasChangesSinceVersion = true
            loadFeedback()
            return entry
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func save(_ entry: FeedbackEntry) {
        do {
            try book.saveFeedback(entry)
            hasChangesSinceVersion = true
            loadFeedback()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(_ entry: FeedbackEntry) {
        do {
            try book.deleteFeedback(entry)
            hasChangesSinceVersion = true
            loadFeedback()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func attachmentURL(_ path: String) -> URL? { book.feedback.attachment(path) }

    /// Inserts text from a feedback entry as a comment at the editor's cursor (or around its selection).
    func insertFeedbackComment(_ text: String, from author: String) async {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, selectedSceneID != nil else { return }
        let comment = String(CriticMarkup.comment(clean, author: author.isEmpty ? nil : author).dropFirst(3).dropLast(3))
        do {
            try await editor.insertComment(comment)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Puts Word comments (by their place in the entry's list) where their passages are today:
    /// in the open scene as one edit that can be undone, in others in their files. Returns those
    /// whose passages aren't in the text any more.
    @discardableResult
    func place(_ comments: [Int], of entry: FeedbackEntry) async -> [Int] {
        await persist()
        let texts = manifest.textIDs.compactMap { id in (try? book.readScene(id)).map { (id: id, text: $0.body) } }
        let placement = CommentPlacement(comments, of: entry, surroundings: book.feedback.surroundings(of: entry), in: texts)
        guard let last = placement.last else { return placement.missing }
        do {
            for (id, text) in placement.texts {
                if id == selectedSceneID {
                    try await editor.replaceText(text)
                } else {
                    var scene = try book.readScene(id)
                    scene.body = text
                    try book.writeScene(scene)
                }
            }
            hasChangesSinceVersion = true
            await persist()
            reloadSceneInfo()
            markPlaced(placement.placed, of: entry)
            if last.id != selectedSceneID { await select(last.id) }
            await editor.reveal(NSRange(location: last.range.lowerBound, length: 0))
        } catch {
            errorMessage = error.localizedDescription
        }
        return placement.missing
    }

    /// Puts a Word comment at the cursor (when its passage can't be found anymore).
    func placeAtCursor(_ index: Int, of entry: FeedbackEntry) async {
        let comment = entry.wordComments[index]
        let text = comment.anchor.isEmpty ? comment.text : "„\(comment.anchor)“: \(comment.text)"
        await insertFeedbackComment(text, from: comment.author)
        await persist()
        markPlaced([index], of: entry)
    }

    private func markPlaced(_ comments: [Int], of entry: FeedbackEntry) {
        do {
            try book.feedback.markPlaced(comments, of: entry)
            hasChangesSinceVersion = true
            loadFeedback()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Reads a returned Word document's comments into a new feedback entry (the file is attached).
    func importWord(_ url: URL, from: String, refersTo: String?, note: String) async -> FeedbackEntry? {
        isBusy = true
        defer { isBusy = false }
        do {
            let comments = try WordDocument.comments(in: url).map(\.comment)
            return addFeedback(from: from, received: Date(), refersTo: refersTo, text: note, attachments: [url], wordComments: comments)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Shows how the open scene changed since the version a piece of feedback is about.
    func compareWithFeedbackVersion(_ entry: FeedbackEntry) async {
        guard let tag = entry.refersTo, let id = selectedSceneID else { return }
        var commit = milestones.first(where: { $0.tag == tag })?.commit
        if commit == nil { commit = await book.git.resolve(tag) }
        guard let commit else { return }
        guard let version = await book.version(ofScene: id, at: commit) else {
            errorMessage = "Diese Szene gab es in der Fassung, auf die sich die Rückmeldung bezieht, noch nicht."
            return
        }
        await compare(with: version)
    }

    func milestoneLabel(_ tag: String?) -> String {
        guard let tag else { return "–" }
        guard let milestone = milestones.first(where: { $0.tag == tag }) else { return tag }
        return "\(milestone.name) (\(milestone.date.formatted(date: .abbreviated, time: .omitted)))"
    }
}
