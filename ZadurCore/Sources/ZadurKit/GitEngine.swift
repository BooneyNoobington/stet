import Foundation

/// A version (or snapshot) as both apps read it, from the git program on the Mac and from
/// libgit2 on the device.
public struct GitCommit: Equatable, Identifiable {
    public static let trailerPrefix = "Crea-"
    /// Stet 1.0's trailers, still read.
    public static let legacyTrailerPrefix = "Stet-"

    public let hash: String
    public let parents: [String]
    /// When it was written (the author's date).
    public let date: Date
    public let author: String
    public let email: String
    /// The message's first paragraph on one line, as git's `%s`.
    public let subject: String
    /// The rest of the message (e.g. the trailers), without the blank line and trimmed, as `%b`.
    public let body: String
    /// The note under `refs/notes/commits`, e.g. a timestamp.
    public let note: String?
    /// The file's path in this commit, in a log of one file (on the Mac it follows renames).
    public let path: String?

    public init(
        hash: String, parents: [String], date: Date, author: String, email: String = "",
        subject: String, body: String, note: String? = nil, path: String? = nil
    ) {
        self.hash = hash
        self.parents = parents
        self.date = date
        self.author = author
        self.email = email
        self.subject = subject
        self.body = body
        self.note = note
        self.path = path
    }

    public var id: String { hash }
    public var shortHash: String { String(hash.prefix(7)) }
    /// Subject and body, as git shows the message (without trailing whitespace).
    public var message: String { body.isEmpty ? subject : subject + "\n\n" + body }

    /// The book's trailers from the message body, by name without prefix: `Crea-Words: 5`
    /// (and Stet 1.0's `Stet-Words: 5`) → `trailers["Words"] == "5"`. Crea's win.
    public var trailers: [String: String] {
        var result: [String: String] = [:]
        var fromCrea = Set<String>()
        for line in body.split(separator: "\n") {
            let prefix = line.hasPrefix(Self.trailerPrefix) ? Self.trailerPrefix : line.hasPrefix(Self.legacyTrailerPrefix) ? Self.legacyTrailerPrefix : nil
            guard let prefix, let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.index(line.startIndex, offsetBy: prefix.count)..<colon])
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if prefix == Self.trailerPrefix { fromCrea.insert(key) } else if fromCrea.contains(key) { continue }
            result[key] = value
        }
        return result
    }
}

/// What ZadurKit needs of git, so that both apps do the same with a book's versions
/// (`BookVersions`): the Mac with the git program (`Git`), Zadur mobile with libgit2
/// (`LibGit2Engine`). Revisions are written as git writes them: `HEAD`, a ref, a commit's
/// hash, `HEAD^{tree}`. It grows as more of `Book` moves here (DESIGN.md §16).
public protocol GitEngine: AnyObject {
    /// The object `revision` names (`git rev-parse --verify`); nil if there's none, e.g. `HEAD`
    /// before the first version.
    func resolve(_ revision: String) async -> String?

    /// The contents of `path` at `revision`; nil if it isn't there.
    func show(_ path: String, at revision: String) async -> Data?

    /// The commits reachable from any of `revisions` that `hiding` doesn't have
    /// (`git log <revisions> ^hiding`), newest first; with a `path`, those in which it changed.
    /// Revisions that name nothing are left out; empty if none names a commit. `followRenames`
    /// where the engine can (the git program can, libgit2 can't).
    func log(from revisions: [String], hiding: String?, path: String?, followRenames: Bool, limit: Int?) async throws -> [GitCommit]

    /// The refs whose names start with `prefix` (e.g. `refs/heads/`), full names, sorted.
    func references(under prefix: String) async -> [String]

    /// The files in `revision`'s tree, every folder deep: path → object id (`git ls-tree -r`).
    func files(at revision: String) async throws -> [String: String]

    /// Stored files by object id (`git cat-file --batch`); ids that aren't there are left out.
    func blobs(_ ids: [String]) async throws -> [String: Data]

    /// True if `ancestor` is `commit` or comes before it.
    func isAncestor(_ ancestor: String, of commit: String) async -> Bool

    /// The working tree as a tree object (what `git add --all` would stage, ignored files left
    /// out), written without touching the book's index.
    func workingTree() async throws -> String

    /// A new, unsigned commit of `tree` that no ref points to yet. By the identity the engine
    /// knows (git's settings on the Mac, the writer's name on the device), else `fallbackName`.
    func commit(tree: String, parents: [String], message: String, fallbackName: String) async throws -> String

    /// Points `name` at `commit`, wherever it pointed before (`git update-ref`).
    func setReference(_ name: String, to commit: String) async throws
}

extension GitEngine {
    /// The log from one revision.
    public func log(from revision: String, hiding: String? = nil, path: String? = nil, followRenames: Bool = false, limit: Int? = nil) async throws -> [GitCommit] {
        try await log(from: [revision], hiding: hiding, path: path, followRenames: followRenames, limit: limit)
    }
}
