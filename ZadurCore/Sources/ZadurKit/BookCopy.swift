import Foundation

public enum CopyError: Error, LocalizedError, Equatable {
    case insideItself
    case busy
    case damaged(String)

    public var errorDescription: String? {
        switch self {
        case .insideItself: "Ein Buch lässt sich nicht in sich selbst sichern. Wähle einen Ort außerhalb des Buchs."
        case .busy: "Git arbeitet noch am Buch (z. B. ein Abgleich mit dem Server). Versuche es gleich noch einmal."
        case .damaged(let problem): "Die Kopie ist nicht vollständig geworden, deshalb hat Zadur sie verworfen: \(problem)"
        }
    }
}

/// The steps of "Sichern unter …" that are the same on the Mac and the iPad.
///
/// The copy is made under a hidden name next to the destination and only renamed when it is
/// complete and its history checks out, so a half copy never looks like a book. On the same disk
/// APFS shares the data until either side changes, so even a large book is copied at once.
public struct BookCopy {
    public let source: URL
    public let destination: URL
    /// The unfinished copy.
    public let staging: URL

    public init(of source: URL, to destination: URL) {
        self.source = source
        self.destination = destination
        staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).zadur-\(UUID().uuidString)", isDirectory: true)
    }

    public static let serverExplanation = "An: dasselbe Buch an einem zweiten Ort; es gleicht sich mit dem Server ab wie ein zweites Gerät. Aus: eine unabhängige Kopie, die du später mit einem anderen Server verbinden kannst."

    /// The destination is in the book itself.
    public var isInsideItself: Bool {
        let source = source.standardizedFileURL.resolvingSymlinksInPath().path
        let parent = destination.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        return (parent + "/" + destination.lastPathComponent).hasPrefix(source + "/")
    }

    /// Copies the files. Then check the copy's history and, if it is to be independent, take the
    /// server away from it.
    public func begin() throws {
        guard !isInsideItself else { throw CopyError.insideItself }
        // A git command still writing would leave a lock in the copy.
        guard !Self.hasGitLocks(in: source) else { throw CopyError.busy }
        try FileManager.default.copyItem(at: source, to: staging)
    }

    /// Gives the copy its name.
    public func finish() throws { try FileManager.default.moveItem(at: staging, to: destination) }

    /// Removes what's left of an unfinished copy; nothing after `finish`.
    public func cleanUp() { try? FileManager.default.removeItem(at: staging) }

    /// Lock files git leaves while it writes (the index, HEAD, settings, refs).
    public static func hasGitLocks(in book: URL) -> Bool {
        let fm = FileManager.default
        let gitFolder = book.appendingPathComponent(".git")
        if ["index.lock", "HEAD.lock", "config.lock", "packed-refs.lock", "shallow.lock"]
            .contains(where: { fm.fileExists(atPath: gitFolder.appendingPathComponent($0).path) }) {
            return true
        }
        let refs = fm.enumerator(atPath: gitFolder.appendingPathComponent("refs").path)
        while let path = refs?.nextObject() as? String {
            if path.hasSuffix(".lock") { return true }
        }
        return false
    }
}
