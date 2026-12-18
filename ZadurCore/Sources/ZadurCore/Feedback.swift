import Foundation

extension Book {
    public var feedback: FeedbackFolder { FeedbackFolder(book: url) }

    /// Open entries first, newest first.
    public func feedbackEntries() -> [FeedbackEntry] { feedback.entries() }

    public func saveFeedback(_ entry: FeedbackEntry) throws { try feedback.save(entry) }

    /// Creates an entry; attachments are copied into `feedback/attachments/`.
    @discardableResult
    public func addFeedback(from: String, received: Date = Date(), refersTo: String?, text: String,
                            attachments: [URL] = [], wordComments: [WordComment] = []) throws -> FeedbackEntry {
        try feedback.add(from: from, received: received, refersTo: refersTo, text: text, attachments: attachments, wordComments: wordComments)
    }

    /// Removes an entry and its attachments (they stay in the history).
    public func deleteFeedback(_ entry: FeedbackEntry) throws { try feedback.delete(entry) }

    /// The version of a scene as it was at `commit` (e.g. the version an export or feedback is about).
    public func version(ofScene id: String, at commit: String) async -> SceneVersion? {
        await BookVersions(engine: git).version(ofScene: id, at: commit)
    }
}
