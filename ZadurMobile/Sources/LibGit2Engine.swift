import Clibgit2
import Foundation
import ZadurKit

/// Zadur mobile's git for what ZadurKit does with a book's versions (`GitEngine`,
/// `BookVersions`): libgit2, one call after the other on the app's git queue, so it never runs
/// alongside a sync or a save.
final class LibGit2Engine: GitEngine {
    /// All of the app's git work runs here (`AppModel.background` too).
    static let queue = DispatchQueue(label: "zadur.git", qos: .userInitiated)

    let repository: GitRepository
    /// Who new commits are by; nil: the `fallbackName` they're given, with `Author.placeholderEmail`.
    let author: Author?

    init(_ repository: GitRepository, author: Author? = nil) {
        self.repository = repository
        self.author = author
    }

    private func onQueue<T>(_ work: @escaping (GitRepository) throws -> T) async throws -> T {
        let repository = repository
        return try await withCheckedThrowingContinuation { continuation in
            Self.queue.async { continuation.resume(with: Result { try work(repository) }) }
        }
    }

    func resolve(_ revision: String) async -> String? {
        try? await onQueue { $0.find(revision)?.hex }
    }

    func show(_ path: String, at revision: String) async -> Data? {
        try? await onQueue { $0.contents(of: path, at: revision) }
    }

    /// Without following renames: libgit2 can't.
    func log(from revisions: [String], hiding: String?, path: String?, followRenames: Bool, limit: Int?) async throws -> [GitCommit] {
        try await onQueue { try $0.log(from: revisions, hiding: hiding, path: path, limit: limit ?? .max) }
    }

    func references(under prefix: String) async -> [String] {
        (try? await onQueue { $0.references(matching: prefix + "*") }) ?? []
    }

    func files(at revision: String) async throws -> [String: String] {
        try await onQueue { try $0.files(at: revision) }
    }

    func blobs(_ ids: [String]) async throws -> [String: Data] {
        try await onQueue { repository in
            var contents: [String: Data] = [:]
            for hex in ids {
                if let id = try? Self.id(hex), let data = repository.blob(id) { contents[hex] = data }
            }
            return contents
        }
    }

    func isAncestor(_ ancestor: String, of commit: String) async -> Bool {
        (try? await onQueue { repository in
            guard let ancestor = repository.find(ancestor), let commit = repository.find(commit) else { return false }
            return repository.isAncestor(ancestor, of: commit)
        }) ?? false
    }

    func workingTree() async throws -> String {
        try await onQueue { try $0.workingTree().hex }
    }

    func commit(tree: String, parents: [String], message: String, fallbackName: String) async throws -> String {
        let author = author ?? .fallback(fallbackName)
        return try await onQueue { repository in
            try repository.commit(tree: Self.id(tree), parents: parents.map(Self.id), message: message, author: author).hex
        }
    }

    func setReference(_ name: String, to commit: String) async throws {
        try await onQueue { try $0.setReference(name, to: Self.id(commit)) }
    }

    // MARK: Branches and tags

    func currentBranch() async -> String? {
        (try? await onQueue { $0.currentBranch }) ?? nil
    }

    func aheadBehind(_ revision: String, _ other: String) async -> (ahead: Int, behind: Int)? {
        (try? await onQueue { repository in
            guard let one = repository.find("\(revision)^{commit}"), let two = repository.find("\(other)^{commit}") else { return nil }
            return repository.aheadBehind(one, two)
        }) ?? nil
    }

    func mergeBase(_ revision: String, _ other: String) async -> String? {
        (try? await onQueue { repository in
            guard let one = repository.find("\(revision)^{commit}"), let two = repository.find("\(other)^{commit}") else { return nil }
            return repository.mergeBase(one, two)?.hex
        }) ?? nil
    }

    func branchDescription(_ branch: String) async -> String? {
        (try? await onQueue { $0.branchDescription(branch) }) ?? nil
    }

    func setBranchDescription(_ branch: String, to text: String) async throws {
        try await onQueue { try $0.setBranchDescription(branch, to: text) }
    }

    func createBranch(_ name: String, at revision: String) async throws {
        try await onQueue { try $0.createBranch(name, at: revision) }
    }

    func renameBranch(_ name: String, to newName: String) async throws {
        try await onQueue { try $0.renameBranch(name, to: newName) }
    }

    func switchBranch(to branch: String) async throws {
        try await onQueue { try $0.switchBranch(to: branch) }
    }

    func fastForward(to commit: String) async throws {
        try await onQueue { try $0.moveForward(to: Self.id(commit), note: "Zadur: vom Server übernommen") }
    }

    func tags(under prefix: String) async -> [GitTag] {
        (try? await onQueue { $0.tags(under: prefix) }) ?? []
    }

    func createTag(_ name: String, at revision: String, message: String, fallbackName: String) async throws {
        let author = author ?? .fallback(fallbackName)
        try await onQueue { try $0.createTag(name, at: revision, message: message, author: author) }
    }

    // MARK: Notes and signatures

    func notes(in ref: String) async -> [String: String] {
        (try? await onQueue { try $0.notes(in: ref) }) ?? [:]
    }

    func setNote(_ text: String, on commit: String, in ref: String, fallbackName: String) async throws {
        let author = author ?? .fallback(fallbackName)
        try await onQueue { try $0.setNote(text, on: Self.id(commit), in: ref, author: author) }
    }

    func mergeNotes(_ other: String, into ref: String, fallbackName: String) async throws {
        let author = author ?? .fallback(fallbackName)
        try await onQueue { try $0.mergeNotes(other, into: ref, author: author) }
    }

    func signatures(of revisions: [String], knownKeys: [SSHPublicKey]) async -> [String: SignatureInfo] {
        (try? await onQueue { repository in
            var found: [String: SignatureInfo] = [:]
            for revision in revisions {
                guard let commit = repository.find("\(revision)^{commit}") else { continue }
                found[revision] = repository.signature(of: commit).map {
                    SignatureInfo(armored: $0.signature, payload: $0.payload, knownKeys: knownKeys, date: $0.date)
                } ?? .unsigned
            }
            return found
        }) ?? [:]
    }

    private static func id(_ hex: String) throws -> git_oid {
        var id = git_oid()
        try LibGit2.check(git_oid_fromstr(&id, hex), "oid")
        return id
    }
}
