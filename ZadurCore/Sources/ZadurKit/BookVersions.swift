import Foundation

/// One state of a scene in the Verlauf: a saved version, or a snapshot of this device's.
public struct SceneVersion: Identifiable, Equatable {
    public let commit: GitCommit
    /// The scene's file in that commit (older if it was renamed since, e.g. by an import).
    public let path: String
    public let isSnapshot: Bool

    public init(commit: GitCommit, path: String, isSnapshot: Bool) {
        self.commit = commit
        self.path = path
        self.isSnapshot = isSnapshot
    }

    public var id: String { commit.hash + (isSnapshot ? "-s" : "") }
}

/// What Zadur does with a book's versions, the same on the Mac and on the device; the git
/// work is the engine's: snapshots, a scene's history and the writing statistics
/// (`writingStats`, in WritingStats.swift); DESIGN.md §16.
public struct BookVersions {
    public let engine: any GitEngine

    public init(engine: any GitEngine) {
        self.engine = engine
    }

    // MARK: Snapshots

    /// Keeps the working tree on this device's hidden ref (`Snapshots.ref`, Crea spec §9.6)
    /// without touching the index, the branch or the visible history. Snapshots follow each
    /// other while the last version stays the same and start again from a new one. Returns the
    /// snapshot, or nil if there's nothing new (or no version yet).
    @discardableResult
    public func snapshot(device: String, fallbackName: String) async throws -> String? {
        guard let head = await engine.resolve("HEAD") else { return nil }
        let ref = Snapshots.ref(device: device)
        let tree = try await engine.workingTree()
        if tree == (await engine.resolve("HEAD^{tree}")) { return nil }
        let previous = await engine.resolve(ref)
        if previous != nil, tree == (await engine.resolve(ref + "^{tree}")) { return nil }

        var parent = head
        if let previous, await engine.isAncestor(head, of: previous) { parent = previous }
        let commit = try await engine.commit(tree: tree, parents: [parent], message: Snapshots.message(device: device), fallbackName: fallbackName)
        try await engine.setReference(ref, to: commit)
        return commit
    }

    // MARK: A scene's history

    /// A scene's saved versions, newest first (following renames where the engine can), with
    /// this device's snapshots since the last version among them by date.
    public func history(ofScene id: String, device: String? = nil, limit: Int? = nil) async throws -> [SceneVersion] {
        let path = "\(SceneFile.folder)/\(id).md"
        let versions = try await engine.log(from: "HEAD", hiding: nil, path: path, followRenames: true, limit: limit)
            .map { SceneVersion(commit: $0, path: $0.path ?? path, isSnapshot: false) }
        guard let device else { return versions }
        let ref = Snapshots.ref(device: device)
        guard await engine.resolve(ref) != nil else { return versions }
        let snapshots = try await engine.log(from: ref, hiding: "HEAD", path: path, followRenames: false, limit: limit)
            .map { SceneVersion(commit: $0, path: $0.path ?? path, isSnapshot: true) }
        return Self.newestFirst(snapshots, versions)
    }

    /// The scene as it was at `revision` (e.g. the version an export or feedback is about); nil
    /// if it wasn't there yet.
    public func version(ofScene id: String, at revision: String) async -> SceneVersion? {
        let path = "\(SceneFile.folder)/\(id).md"
        guard let commit = await engine.resolve(revision + "^{commit}"), await engine.show(path, at: commit) != nil,
              let info = try? await engine.log(from: [commit], hiding: nil, path: nil, followRenames: false, limit: 1).first
        else { return nil }
        return SceneVersion(commit: info, path: path, isSnapshot: false)
    }

    /// The scene's prose in `version` (without its front matter).
    public func text(of version: SceneVersion) async -> String? {
        guard let data = await engine.show(version.path, at: version.commit.hash) else { return nil }
        // Files from before an import have no front matter; parse takes both.
        return SceneFile.parse(id: "", text: String(decoding: data, as: UTF8.self)).body
    }

    /// Both lists as they come (newest first), with each snapshot before the first version
    /// that isn't newer: at the same second, the snapshot was made after.
    static func newestFirst(_ snapshots: [SceneVersion], _ versions: [SceneVersion]) -> [SceneVersion] {
        var result: [SceneVersion] = []
        var remaining = versions[...]
        for snapshot in snapshots {
            while let next = remaining.first, next.commit.date > snapshot.commit.date {
                result.append(next)
                remaining = remaining.dropFirst()
            }
            result.append(snapshot)
        }
        return result + remaining
    }
}
