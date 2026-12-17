import Clibgit2
import Foundation
import ZadurKit

/// Two versions of a book being brought together by the Mac's rules (ZadurKit's Merging.swift;
/// how the Mac goes about it is in Adoption.swift): this device's main version and the server's,
/// or the main version and an experiment being adopted. The structure is merged as a structure,
/// a scene's front matter and prose each on their own. What's left is for the writer to decide
/// (`conflicts`).
///
/// All of it happens in memory. The book's files change only in `finish`, so to cancel a merge is
/// to forget it, and it may wait for decisions as long as it likes: should iOS end the app
/// meanwhile, the next sync (or adoption) starts it again.
final class BookMerge {
    /// What comes into the main version.
    enum Source: Equatable {
        /// The server's main version, as versions name it (`origin/main`).
        case server(upstream: String)
        /// An experiment, with the writer's name for it.
        case experiment(branch: String, name: String)
    }

    /// A conflict as the writer sees it.
    struct Question: Identifiable {
        let conflict: MergeConflict
        /// The scene's or wiki entry's title; the path of other files.
        let title: String
        /// For a file one side deleted: what the other side has, as text.
        let remaining: String?
        var id: String { conflict.path }
    }

    let questions: [Question]
    var conflicts: [MergeConflict] { questions.map(\.conflict) }

    let ours: git_oid, theirs: git_oid
    let source: Source
    private let repository: GitRepository
    private let files: MergedFiles
    /// Both sides of every conflict.
    private let sides: [String: MergedFiles.Conflict]
    private let ourManifest: Manifest, theirManifest: Manifest
    /// The merged structure, before any decision.
    private let structure: Data

    init(_ repository: GitRepository, ours: git_oid, theirs: git_oid, source: Source) throws {
        self.repository = repository
        self.ours = ours
        self.theirs = theirs
        self.source = source
        let files = try repository.merge(ours, theirs)
        let conflicts = try files.conflicts()

        // The structure: git's merge of manuscript.yaml line by line only counts if one side left it alone.
        func manifest(at commit: git_oid) throws -> Manifest {
            guard let data = repository.contents(of: Manifest.fileName, at: commit.hex) else { throw MergeError.noStructure }
            return try Manifest.parse(String(decoding: data, as: UTF8.self))
        }
        let o = try manifest(at: ours), t = try manifest(at: theirs)
        let base = repository.mergeBase(ours, theirs).flatMap { try? manifest(at: $0) }
        if o != base, t != base {
            try files.put(Data(Manifest.merge(base: base, ours: o, theirs: t).yaml().utf8), at: Manifest.fileName)
        } else if conflicts.contains(where: { $0.path == Manifest.fileName }) {
            // One side only wrote the same structure differently.
            let data = repository.contents(of: Manifest.fileName, at: (o == base ? theirs : ours).hex)
            try files.put(data ?? Data(), at: Manifest.fileName)
        }

        var questions: [Question] = []
        for conflict in conflicts where conflict.path != Manifest.fileName {
            guard let kind = try Self.settle(conflict, in: files, repository) else { continue }
            let left = (conflict.ours ?? conflict.theirs).flatMap { repository.blob($0.id) }.flatMap(Self.text)
            questions.append(Question(
                conflict: MergeConflict(path: conflict.path, kind: kind),
                title: Self.title(of: conflict.path, text: left),
                remaining: conflict.ours == nil || conflict.theirs == nil ? left.map { SceneFile.parse(id: "", text: $0).body } : nil
            ))
        }
        // Scenes as they follow each other in the book, then everything else.
        let order = o.sceneIDs + t.sceneIDs
        func rank(_ question: Question) -> Int { question.conflict.sceneID.flatMap { order.firstIndex(of: $0) } ?? .max }
        self.questions = questions.sorted { (rank($0), $0.id) < (rank($1), $1.id) }
        self.files = files
        sides = Dictionary(conflicts.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        ourManifest = o
        theirManifest = t
        structure = files.contents(Manifest.fileName) ?? Data()
    }

    /// Brings a file both sides changed together, or returns what the writer has to decide.
    private static func settle(_ conflict: MergedFiles.Conflict, in files: MergedFiles, _ repository: GitRepository) throws -> MergeConflict.Kind? {
        let path = conflict.path
        switch (conflict.ours, conflict.theirs) {
        case (nil, nil):
            try files.remove(path)
            return nil
        case (let side?, nil), (nil, let side?):
            if conflict.base != nil { return conflict.ours == nil ? .deletedInMain : .deletedInExperiment }
            try files.put(side, at: path)  // new on one side only
            return nil
        case (let ours?, let theirs?):
            func text(_ side: MergedFiles.Side?) -> String? { side.flatMap { repository.blob($0.id) }.flatMap(Self.text) }
            guard let o = text(ours), let t = text(theirs) else { return .whole }
            let b = text(conflict.base)
            let merged: (text: String, clean: Bool)
            if let id = MergeConflict(path: path, kind: .whole).sceneID {
                let (base, ours, theirs) = (b.map { SceneFile.parse(id: id, text: $0) }, SceneFile.parse(id: id, text: o), SceneFile.parse(id: id, text: t))
                let parts = SceneFile.mergingParts(base: base, ours: ours, theirs: theirs)
                var scene = parts.scene, clean = true
                if parts.bothChangedProse {
                    (scene.body, clean) = try GitRepository.mergeTexts(base: base?.body ?? "", ours: ours.body, theirs: theirs.body, likeMergeFile: true)
                }
                merged = (scene.serialized(), clean)
            } else {
                merged = try GitRepository.mergeTexts(base: b ?? "", ours: o, theirs: t, likeMergeFile: false)
            }
            if !merged.clean { return ConflictSegment.parse(merged.text).map(MergeConflict.Kind.text) ?? .whole }
            try files.put(Data(merged.text.utf8), at: path, mode: ours.mode)
            return nil
        }
    }

    /// nil if it isn't text.
    private static func text(_ data: Data) -> String? {
        data.contains(0) ? nil : String(data: data, encoding: .utf8)
    }

    private static func title(of path: String, text: String?) -> String {
        guard path.hasSuffix(".md"), let text else { return path }
        let file = SceneFile.parse(id: "", text: text)
        return path.hasPrefix(SceneFile.folder + "/") ? file.displayTitle : file.title ?? path
    }

    /// Completes the merge: one version with both as parents, whose files are then the book's.
    func finish(_ decisions: MergeDecisions, author: Author) throws -> String {
        guard let head = repository.resolve("HEAD"), head.hex == ours.hex, try repository.changedPaths().isEmpty else { throw MergeError.outdated }

        var manifest = try Manifest.parse(String(decoding: structure, as: UTF8.self))
        let before = manifest
        for conflict in conflicts.sorted(by: { $0.path < $1.path }) {  // as on the Mac
            guard let resolution = decisions.resolution(for: conflict), let sides = sides[conflict.path] else { throw MergeError.undecided }
            switch resolution {
            case .text(let text):
                try files.put(Data(text.utf8), at: conflict.path, mode: sides.ours?.mode ?? sides.theirs!.mode)
            case .keep:
                if let side = sides.ours ?? sides.theirs { try files.put(side, at: conflict.path) }
                if let id = conflict.sceneID, !manifest.sceneIDs.contains(id) {
                    manifest.putBack(id, ours: ourManifest, theirs: theirManifest)
                }
            case .delete:
                try files.remove(conflict.path)
            case .main:
                if let side = sides.ours { try files.put(side, at: conflict.path) }
            case .experiment:
                if let side = sides.theirs { try files.put(side, at: conflict.path) }
            }
        }
        // Structure and files stay consistent: no entries for deleted scenes.
        func path(_ id: String) -> String { "\(SceneFile.folder)/\(id).md" }
        for id in manifest.sceneIDs + manifest.pageSceneIDs where !files.contains(path(id)) { manifest.removeScene(id) }
        try files.put(manifest == before ? structure : Data(manifest.yaml().utf8), at: Manifest.fileName)

        let words = manifest.sceneIDs.reduce(0) { sum, id in
            sum + (files.contents(path(id)).map { TextStats.words(in: SceneFile.parse(id: id, text: String(decoding: $0, as: UTF8.self)).body) } ?? 0)
        }
        let message = switch source {
        case .server(let upstream): VersionMessage.merged(upstream: upstream, tip: theirs.hex, words: words)
        case .experiment(let branch, let name): VersionMessage.adopted(experiment: name, branch: branch, tip: theirs.hex, words: words)
        }
        return try repository.commitMerge(files, of: ours, and: theirs, message: message, author: author)
    }
}

enum MergeError: Error, LocalizedError {
    case noStructure
    case outdated
    case undecided

    var errorDescription: String? {
        switch self {
        case .noStructure: "Eine der beiden Fassungen ist kein Buch von Zadur (keine \(Manifest.fileName))."
        case .outdated: "Das Buch hat sich inzwischen geändert. Bitte noch einmal abgleichen."
        case .undecided: "Noch ist nicht alles entschieden."
        }
    }
}

/// The decisions made so far in an unfinished merge, in the book's `.git` folder: iOS ends apps
/// in the background, and nobody wants to decide everything twice. They count only for a merge of
/// the same two versions.
struct MergeNotes {
    private struct Saved: Codable {
        let ours: String, theirs: String
        let decisions: MergeDecisions
    }

    private let file: URL

    init(book: URL) { file = book.appendingPathComponent(".git/zadur-merge.json") }

    func decisions(for merge: BookMerge) -> MergeDecisions? {
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.ours == merge.ours.hex, saved.theirs == merge.theirs.hex
        else { return nil }
        return saved.decisions
    }

    func save(_ decisions: MergeDecisions, for merge: BookMerge) {
        try? JSONEncoder().encode(Saved(ours: merge.ours.hex, theirs: merge.theirs.hex, decisions: decisions)).write(to: file, options: .atomic)
    }

    func forget() { try? FileManager.default.removeItem(at: file) }
}
