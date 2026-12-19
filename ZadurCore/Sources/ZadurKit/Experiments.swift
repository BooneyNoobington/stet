import Foundation

// Experiments and milestones, the same on the Mac and on the device (DESIGN.md §6, §16): the
// branches and tags, what an experiment changed, and how a sync treats experiments. Saving and
// merging stay each app's: the Mac merges in the working tree with the git program
// (Adoption.swift), Zadur mobile in memory with libgit2; both by the rules in Merging.swift.

/// An experiment: a branch `experiments/<slug>` (or `shelved/<slug>` once set aside).
public struct Experiment: Identifiable, Equatable {
    public let branch: String
    public let name: String
    public let isShelved: Bool
    public let tip: String
    public let lastChange: Date
    /// Versions in the experiment that the main version doesn't have.
    public let ahead: Int
    /// Versions in the main version that the experiment doesn't have.
    public let behind: Int
    /// False for branches from before Zadur (no manuscript.yaml); those can't be opened.
    public let isZadurBook: Bool

    public var id: String { branch }
    /// Everything in it is already part of the main version. Adopting always adds a version
    /// to the main version, so one that was only just started (nothing of its own yet, and
    /// the main version not further) doesn't count.
    public var isAdopted: Bool { ahead == 0 && behind > 0 }
}

/// A named point in the history (annotated tag `milestone/<slug>`), e.g. "An den Club geschickt".
public struct Milestone: Identifiable, Equatable {
    public let tag: String
    public let name: String
    public let note: String?
    public let commit: String
    public let date: Date
    public var id: String { tag }
    /// Set automatically by an export (`export/…`), not by the writer.
    public var isExport: Bool { tag.hasPrefix(BookVersions.exportTagPrefix) }
}

/// What an experiment changed since it started, for the "adopt" overview.
public struct ExperimentChanges: Equatable {
    public struct SceneChange: Identifiable, Equatable {
        public enum Kind: Equatable { case added, edited, removed }
        public let id: String
        public let title: String
        public let kind: Kind
        public let wordsDelta: Int
    }

    public var scenes: [SceneChange] = []
    public var structureChanged = false
    public var otherFiles: [String] = []
    /// How many scenes the main version changed in the meantime.
    public var mainChangedScenes = 0
    public var isEmpty: Bool { scenes.isEmpty && !structureChanged && otherFiles.isEmpty }

    public init() {}
}

public enum ExperimentError: Error, LocalizedError {
    case noSuchVersion(String)
    case notAZadurVersion(String)
    case adoptionInProgress
    case unresolvedConflicts
    case emptyName

    public var errorDescription: String? {
        switch self {
        case .noSuchVersion(let name): "„\(name)“ gibt es nicht."
        case .notAZadurVersion(let name): "„\(name)“ stammt aus der Zeit vor Zadur und kann nicht geöffnet werden. Übernehmen lässt es sich trotzdem."
        case .adoptionInProgress: "Gerade läuft eine Übernahme. Schließ sie zuerst ab oder brich sie ab."
        case .unresolvedConflicts: "Es sind noch nicht alle Stellen geklärt."
        case .emptyName: "Das Experiment braucht einen Namen."
        }
    }
}

extension BookVersions {
    public static let experimentPrefix = "experiments/"
    public static let shelvedPrefix = "shelved/"
    public static let milestonePrefix = "milestone/"
    /// Set by an export, not by the writer.
    public static let exportTagPrefix = "export/"
    /// What the writer sees for the main version.
    public static let mainVersionName = "Hauptfassung"

    // MARK: Branch basics

    /// The main version's branch (`main`, or `master` in older repositories).
    public func mainBranch() async -> String {
        for candidate in ["main", "master"] where await engine.resolve("refs/heads/\(candidate)") != nil {
            return candidate
        }
        return await engine.currentBranch() ?? "main"
    }

    public func currentBranch() async -> String {
        await engine.currentBranch() ?? "main"
    }

    /// `slug`, or `slug-2`, `slug-3` … if a ref of that name is taken in any of `namespaces`
    /// (`heads/experiments/`, `tags/milestone/`).
    package func uniqueName(_ slug: String, among namespaces: [String]) async -> String {
        var candidate = slug
        var counter = 2
        while true {
            var taken = false
            for space in namespaces where await engine.resolve("refs/\(space)\(candidate)") != nil { taken = true }
            if !taken { return candidate }
            candidate = "\(slug)-\(counter)"
            counter += 1
        }
    }

    /// The name the writer gave a branch (kept as its description), or one made from its slug.
    public func displayName(ofBranch branch: String) async -> String {
        if branch == (await mainBranch()) { return Self.mainVersionName }
        if let text = await engine.branchDescription(branch)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }
        let short = branch.hasPrefix(Self.experimentPrefix) ? String(branch.dropFirst(Self.experimentPrefix.count))
            : branch.hasPrefix(Self.shelvedPrefix) ? String(branch.dropFirst(Self.shelvedPrefix.count)) : branch
        return short.replacingOccurrences(of: "-", with: " ")
    }

    /// False for a branch from before Zadur (no manuscript.yaml).
    public func isZadurBook(_ revision: String) async -> Bool {
        await engine.show(Manifest.fileName, at: revision) != nil
    }

    // MARK: Listing

    /// The experiments, active and shelved, the most recently changed first.
    public func experiments() async -> [Experiment] {
        let main = "refs/heads/" + (await mainBranch())
        var result: [Experiment] = []
        for prefix in [Self.experimentPrefix, Self.shelvedPrefix] {
            for ref in await engine.references(under: "refs/heads/" + prefix) {
                guard let tip = try? await engine.log(from: ref, limit: 1).first else { continue }
                let branch = String(ref.dropFirst("refs/heads/".count))
                let counts = await engine.aheadBehind(ref, main)
                result.append(Experiment(
                    branch: branch,
                    name: await displayName(ofBranch: branch),
                    isShelved: prefix == Self.shelvedPrefix,
                    tip: tip.hash,
                    lastChange: tip.date,
                    ahead: counts?.ahead ?? 0,
                    behind: counts?.behind ?? 0,
                    isZadurBook: await isZadurBook(ref)
                ))
            }
        }
        return result.sorted { ($0.lastChange, $1.branch) > ($1.lastChange, $0.branch) }
    }

    // MARK: Starting, switching, shelving

    /// Starts an experiment from the current version and opens it. With `carryChanges`, unsaved
    /// changes move into the experiment; otherwise `save` first saves them where they are.
    @discardableResult
    public func startExperiment(named name: String, carryChanges: Bool, save: () async throws -> Void) async throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ExperimentError.emptyName }
        if !carryChanges { try await save() }
        let slug = await uniqueName(Slug.make(trimmed), among: ["heads/" + Self.experimentPrefix, "heads/" + Self.shelvedPrefix])
        let branch = Self.experimentPrefix + slug
        try await engine.createBranch(branch, at: "HEAD")
        try await engine.switchBranch(to: branch)
        try await engine.setBranchDescription(branch, to: trimmed)
        return branch
    }

    /// Saves pending changes where they are (`save`), then opens `branch`. False if it was open
    /// already.
    @discardableResult
    public func switchTo(_ branch: String, save: () async throws -> Void) async throws -> Bool {
        guard await engine.resolve("refs/heads/\(branch)") != nil else { throw ExperimentError.noSuchVersion(branch) }
        guard branch != (await currentBranch()) else { return false }
        guard await isZadurBook("refs/heads/\(branch)") else {
            throw ExperimentError.notAZadurVersion(await displayName(ofBranch: branch))
        }
        try await save()
        try await engine.switchBranch(to: branch)
        return true
    }

    /// Sets an experiment aside (`shelved/…`). Nothing is deleted. If it is open, the main
    /// version opens first (`save` saves pending changes); then the result is true.
    @discardableResult
    public func shelve(_ branch: String, save: () async throws -> Void) async throws -> Bool {
        guard branch.hasPrefix(Self.experimentPrefix) else { return false }
        var switched = false
        if branch == (await currentBranch()) { switched = try await switchTo(await mainBranch(), save: save) }
        let slug = String(branch.dropFirst(Self.experimentPrefix.count))
        let target = Self.shelvedPrefix + (await uniqueName(slug, among: ["heads/" + Self.shelvedPrefix]))
        try await engine.renameBranch(branch, to: target)
        return switched
    }

    /// Brings a shelved experiment back.
    public func unshelve(_ branch: String) async throws {
        guard branch.hasPrefix(Self.shelvedPrefix) else { return }
        let slug = String(branch.dropFirst(Self.shelvedPrefix.count))
        let target = Self.experimentPrefix + (await uniqueName(slug, among: ["heads/" + Self.experimentPrefix]))
        try await engine.renameBranch(branch, to: target)
    }

    // MARK: What an experiment changed

    public func changes(in branch: String) async throws -> ExperimentChanges {
        let main = "refs/heads/" + (await mainBranch()), tip = "refs/heads/\(branch)"
        guard await engine.resolve(tip) != nil else { throw ExperimentError.noSuchVersion(branch) }
        guard let base = await engine.mergeBase(main, tip) else { throw ExperimentError.noSuchVersion(branch) }
        let before = try await engine.files(at: base), after = try await engine.files(at: tip)
        let inMain = try await engine.files(at: main)

        var changes = ExperimentChanges()
        let folder = SceneFile.folder + "/"
        var scenePaths: [String] = []
        for path in Set(before.keys).union(after.keys).sorted() where before[path] != after[path] {
            if path == Manifest.fileName { changes.structureChanged = true; continue }
            guard path.hasPrefix(folder), path.hasSuffix(".md") else {
                changes.otherFiles.append(path)
                continue
            }
            scenePaths.append(path)
        }
        let texts = try await engine.blobs(scenePaths.flatMap { [before[$0], after[$0]].compactMap { $0 } })
        for path in scenePaths {
            let id = String(path.dropFirst(folder.count).dropLast(3))
            func scene(_ blob: String?) -> SceneFile? {
                blob.flatMap { texts[$0] }.map { SceneFile.parse(id: id, text: String(decoding: $0, as: UTF8.self)) }
            }
            let old = scene(before[path]), new = scene(after[path])
            let kind: ExperimentChanges.SceneChange.Kind = before[path] == nil ? .added : after[path] == nil ? .removed : .edited
            let delta = (new.map { TextStats.words(in: $0.body) } ?? 0) - (old.map { TextStats.words(in: $0.body) } ?? 0)
            changes.scenes.append(.init(id: id, title: (new ?? old)?.displayTitle ?? id, kind: kind, wordsDelta: delta))
        }
        changes.mainChangedScenes = Set(before.keys).union(inMain.keys)
            .filter { $0.hasPrefix(folder) && before[$0] != inMain[$0] }.count
        return changes
    }

    /// What adopting some of an experiment's scenes brings: their files there, the
    /// experiment's structure (where a new scene goes, `Manifest.place`), and the message of
    /// the version that takes them in.
    public struct ScenesToAdopt {
        public let scenes: [(id: String, data: Data)]
        public let structure: Manifest?
        public let subject: String
        public let trailers: [String]
    }

    public func scenesToAdopt(_ ids: [String], from branch: String) async -> ScenesToAdopt {
        let ref = "refs/heads/\(branch)"
        let structure = await engine.show(Manifest.fileName, at: ref).flatMap { try? Manifest.parse(String(decoding: $0, as: UTF8.self)) }
        var scenes: [(id: String, data: Data)] = [], titles: [String] = []
        for id in ids {
            guard let data = await engine.show("\(SceneFile.folder)/\(id).md", at: ref) else { continue }
            scenes.append((id, data))
            titles.append(SceneFile.parse(id: id, text: String(decoding: data, as: UTF8.self)).displayTitle)
        }
        let name = await displayName(ofBranch: branch)
        let tip = await engine.resolve(ref) ?? ""
        return ScenesToAdopt(
            scenes: scenes, structure: structure,
            subject: "Aus Experiment „\(name)“ übernommen: " + VersionMessage.list(titles),
            trailers: ["\(GitCommit.trailerPrefix)Adopted-From: \(branch) \(tip)"]
        )
    }

    // MARK: Milestones

    /// The writer's milestones and the exports' marks, newest first.
    public func milestones() async -> [Milestone] {
        let tags = await engine.tags(under: Self.milestonePrefix) + (await engine.tags(under: Self.exportTagPrefix))
        return tags.map { tag in
            Milestone(tag: tag.name, name: tag.subject, note: tag.body.isEmpty ? nil : tag.body, commit: tag.commit, date: tag.date)
        }
        .sorted { ($0.date, $1.tag) > ($1.date, $0.tag) }
    }

    /// Marks the version an export shows: annotated tag `export/<date>-<format>`. Returns its name.
    @discardableResult
    public func markExport(_ format: ExportFormat, fileName: String, fallbackName: String, date: Date = Date()) async throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let slug = "\(formatter.string(from: date))-\(format.tagName)"
        let name = Self.exportTagPrefix + (await uniqueName(slug, among: ["tags/" + Self.exportTagPrefix]))
        try await engine.createTag(name, at: "HEAD", message: "Export: \(format.label)\n\nDatei: \(fileName)\n", fallbackName: fallbackName)
        return name
    }

    /// Marks the current version with a milestone, after `save` saved pending changes.
    @discardableResult
    public func setMilestone(name: String, note: String? = nil, fallbackName: String, save: () async throws -> Void) async throws -> Milestone? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ExperimentError.emptyName }
        try await save()
        let tag = Self.milestonePrefix + (await uniqueName(Slug.make(trimmed), among: ["tags/" + Self.milestonePrefix]))
        var message = trimmed
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty { message += "\n\n" + note }
        try await engine.createTag(tag, at: "HEAD", message: message + "\n", fallbackName: fallbackName)
        return await milestones().first { $0.tag == tag }
    }

    // MARK: Syncing experiments

    /// How a branch here stands to the server's.
    public enum Relation: Equatable { case same, ahead(Int), behind(Int), diverged }

    public func relation(_ local: String, _ remote: String) async -> Relation {
        guard let counts = await engine.aheadBehind(local, remote) else { return .same }
        switch (counts.ahead, counts.behind) {
        case (0, 0): return .same
        case (let ahead, 0): return .ahead(ahead)
        case (0, let behind): return .behind(behind)
        default: return .diverged
        }
    }

    /// What to say of an experiment that has new versions here and on the server.
    public func wentOnApart(_ branch: String) async -> String {
        "„\(await displayName(ofBranch: branch))“ wurde auf mehreren Geräten bearbeitet und wird erst einmal nicht abgeglichen."
    }

    /// What a sync did with the experiments.
    public struct ExperimentSync: Equatable {
        /// Branches that came new from the server or moved forward to its versions.
        public var updated: [String] = []
        public var warnings: [String] = []
        /// The open experiment moved forward: its files changed.
        public var movedCurrent = false

        public init() {}
    }

    /// Brings in the experiments (and shelved ones) that the server has, after a fetch into
    /// `refs/remotes/<remote>/`: new ones become branches here, ones with new versions there move
    /// forward. One that both sides added to stays as it is, with a warning. An experiment
    /// shelved on one device is shelved on the others. `save` saves the open experiment's
    /// pending work before it moves.
    public func integrateExperiments(remote: String, current: String, save: () async throws -> Void) async throws -> ExperimentSync {
        var result = ExperimentSync()
        let prefix = "refs/remotes/\(remote)/"
        let remoteRefs = await engine.references(under: prefix + Self.experimentPrefix)
            + (await engine.references(under: prefix + Self.shelvedPrefix))
        for remoteRef in remoteRefs {
            let branch = String(remoteRef.dropFirst(prefix.count))
            let local = "refs/heads/\(branch)"
            guard let remoteTip = await engine.resolve(remoteRef) else { continue }

            if await engine.resolve(local) == nil {
                // Shelved here, the old name is still on the server: don't bring it back.
                if branch.hasPrefix(Self.experimentPrefix) {
                    let shelvedHere = "refs/heads/" + Self.shelvedPrefix + branch.dropFirst(Self.experimentPrefix.count)
                    if let shelvedTip = await engine.resolve(shelvedHere), await engine.isAncestor(remoteTip, of: shelvedTip) { continue }
                }
                // Shelved on another device: the same experiment is still active here.
                if branch.hasPrefix(Self.shelvedPrefix) {
                    let active = Self.experimentPrefix + branch.dropFirst(Self.shelvedPrefix.count)
                    if await engine.resolve("refs/heads/\(active)") == remoteTip, active != current {
                        try await engine.renameBranch(active, to: branch)
                        continue
                    }
                }
                try await engine.createBranch(branch, at: remoteTip)
                result.updated.append(branch)
                continue
            }
            var state = await relation(local, remoteRef)
            if case .behind = state, branch == current {
                try await save()  // pending work here first
                state = await relation(local, remoteRef)
            }
            switch state {
            case .behind:
                if branch == current {
                    try await engine.fastForward(to: remoteTip)
                    result.movedCurrent = true
                } else {
                    try await engine.setReference(local, to: remoteTip)
                }
                result.updated.append(branch)
            case .diverged:
                result.warnings.append(await wentOnApart(branch))
            case .same, .ahead:
                break
            }
        }
        return result
    }

    /// What a sync sends, besides the tags: every branch that is new here or ahead of the
    /// server's (behind or both: that would lose work), the server's old name of an experiment
    /// shelved here, `notes` that are new here, and this device's snapshots (forced: they are only
    /// ever this device's).
    public func pushSpecs(remote: String, device: String, notes: [String] = []) async -> [String] {
        var specs: [String] = []
        let branches = await engine.references(under: "refs/heads/")
        for ref in branches {
            let tracking = "refs/remotes/\(remote)/" + ref.dropFirst("refs/heads/".count)
            if await engine.resolve(tracking) != nil {
                guard case .ahead = await relation(ref, tracking) else { continue }
            }
            specs.append("\(ref):\(ref)")
        }
        // An experiment shelved here: its old name goes from the server (the work stays under shelved/).
        for ref in branches where ref.hasPrefix("refs/heads/" + Self.shelvedPrefix) {
            let active = Self.experimentPrefix + ref.dropFirst(("refs/heads/" + Self.shelvedPrefix).count)
            if let remoteTip = await engine.resolve("refs/remotes/\(remote)/\(active)"), remoteTip == (await engine.resolve(ref)),
               await engine.resolve("refs/heads/\(active)") == nil
            {
                specs.append(":refs/heads/\(active)")
            }
        }
        for ref in notes {
            guard let ours = await engine.resolve(ref), ours != (await engine.resolve(Self.serverNotes(ref, remote))) else { continue }
            specs.append("\(ref):\(ref)")
        }
        let snapshot = Snapshots.ref(device: device)
        if await engine.resolve(snapshot) != nil { specs.append("+\(snapshot):\(snapshot)") }
        return specs
    }

    // MARK: Notes

    /// Notes that travel with the book: version notes and timestamps.
    public static let syncedNotes = ["refs/notes/commits", BookStamps.notesRef, BookStamps.legacyNotesRef]

    /// Where a fetch puts the server's `ref`: apart from this device's.
    private static func serverNotes(_ ref: String, _ remote: String) -> String {
        "refs/notes/\(remote)/" + ref.dropFirst("refs/notes/".count)
    }

    /// After a fetch: the server's notes with this device's. Both sides' lines are kept (every
    /// line of a note stands on its own).
    public func mergeNotes(remote: String, fallbackName: String) async throws {
        for ref in Self.syncedNotes {
            let server = Self.serverNotes(ref, remote)
            guard let theirs = await engine.resolve(server) else { continue }
            guard let ours = await engine.resolve(ref) else {
                try await engine.setReference(ref, to: theirs)
                continue
            }
            if ours == theirs { continue }
            try await engine.mergeNotes(server, into: ref, fallbackName: fallbackName)
        }
    }
}
