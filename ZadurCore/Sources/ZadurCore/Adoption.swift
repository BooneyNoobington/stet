import Foundation

// Merging an experiment, or the server's version, into the main version. The rules it follows
// (structure, conflicts, decisions) are in Merging.swift.

public enum AdoptionResult: Equatable {
    case adopted(commit: String)
    case conflicts([MergeConflict])
    case nothingNew
}

// MARK: - Adopting experiments

extension Book {
    private var adoptionMarkerURL: URL { url.appendingPathComponent(".git/STET_ADOPTING") }

    /// What is being merged, if a merge (adoption or server sync) was started and not yet finished
    /// or cancelled. `fromServer` is true when the main version is being merged with the server's.
    public func adoptionInProgress() async -> (branch: String, name: String, fromServer: Bool)? {
        guard await git.resolve("MERGE_HEAD") != nil else { return nil }
        let marker = (try? String(contentsOf: adoptionMarkerURL, encoding: .utf8)) ?? "?"
        let branch = marker.split(separator: "\n").first.map(String.init) ?? "?"
        let fromServer = branch.hasPrefix(Self.remoteName + "/")
        return (branch, fromServer ? "Server" : await displayName(ofBranch: branch), fromServer)
    }

    /// Merges an experiment into the main version. Pending changes are saved as versions first.
    /// Structure (manuscript.yaml) is merged by Zadur; what's left for the writer comes back as conflicts.
    public func adopt(_ branch: String) async throws -> AdoptionResult {
        guard await git.resolve("refs/heads/\(branch)") != nil else { throw ExperimentError.noSuchVersion(branch) }
        return try await merge(branch)
    }

    /// Merges `ref` (a local branch, or the server's main version) into the main version.
    func merge(_ branch: String) async throws -> AdoptionResult {
        guard await adoptionInProgress() == nil else { throw ExperimentError.adoptionInProgress }
        guard await git.resolve(branch) != nil else { throw ExperimentError.noSuchVersion(branch) }
        let main = await mainBranch()
        if await currentBranch() != main { try await switchTo(main) } else { _ = try await saveVersion() }

        let contained = try await git.run(["merge-base", "--is-ancestor", branch, "HEAD"], allowedStatus: [0, 1])
        if contained.status == 0 { return .nothingNew }
        let base = try await git.run(["merge-base", "HEAD", branch]).string.trimmingCharacters(in: .whitespacesAndNewlines)

        try Data(branch.utf8).write(to: adoptionMarkerURL)
        let identity = await git.identityArguments(fallbackName: manifest.authors.first ?? "Zadur")
        try await git.run(identity + ["merge", "--no-ff", "--no-commit", "--quiet", branch], allowedStatus: [0, 1])
        guard await git.resolve("MERGE_HEAD") != nil else {
            try? FileManager.default.removeItem(at: adoptionMarkerURL)
            throw GitError(arguments: ["merge"], status: 1, stderr: "git hat die Übernahme nicht begonnen")
        }
        try await mergeManifest(base: base, branch: branch)
        try await mergeScenesSeparately()

        let conflicts = try await currentConflicts()
        if conflicts.isEmpty { return .adopted(commit: try await finishAdoption()) }
        return .conflicts(conflicts)
    }

    /// The book's structure in the version `revision`.
    private func manifest(at revision: String) async -> Manifest? {
        await git.show(Manifest.fileName, at: revision).flatMap { try? Manifest.parse(String(decoding: $0, as: UTF8.self)) }
    }

    /// If both sides changed the structure, replace git's text merge with a structural one.
    private func mergeManifest(base: String, branch: String) async throws {
        let b = await manifest(at: base)
        guard let o = await manifest(at: "HEAD"), let t = await manifest(at: branch) else { return }
        if o != b && t != b {
            let merged = Manifest.merge(base: b, ours: o, theirs: t)
            try Data(merged.yaml().utf8).write(to: url.appendingPathComponent(Manifest.fileName), options: .atomic)
            try await git.run(["add", "--", Manifest.fileName])
        }
        try reload()
    }

    /// For conflicted scenes, merges the front matter and the prose on their own
    /// (`SceneFile.mergingParts`). What still conflicts is then only prose.
    private func mergeScenesSeparately() async throws {
        for conflict in try await currentConflicts() {
            guard case .text = conflict.kind, let id = conflict.sceneID else { continue }
            func stage(_ n: Int) async -> SceneFile? {
                await git.show(conflict.path, at: ":\(n)").map { SceneFile.parse(id: id, text: String(decoding: $0, as: UTF8.self)) }
            }
            guard let ours = await stage(2), let theirs = await stage(3) else { continue }
            var base = await stage(1)
            if base == nil, let title = ours.title ?? theirs.title {
                base = await preZadurVersion(ofSceneTitled: title, id: id)
            }

            var (merged, bothChangedProse) = SceneFile.mergingParts(base: base, ours: ours, theirs: theirs)
            var clean = true
            if bothChangedProse {
                (merged.body, clean) = try await mergeText(base: base?.body ?? "", ours: ours.body, theirs: theirs.body)
            }
            try Data(merged.serialized().utf8).write(to: url.appendingPathComponent(conflict.path), options: .atomic)
            if clean { try await git.run(["add", "--", conflict.path]) }
        }
    }

    /// Both sides of a merge may have converted the same pre-Zadur file into a scene (two imported
    /// branches). When git doesn't pair them up as a rename (small files), the common ancestor is
    /// the old file named after the scene's title, e.g. `Szenen/Ankunft.md`.
    private func preZadurVersion(ofSceneTitled title: String, id: String) async -> SceneFile? {
        guard let base = try? await git.run(["merge-base", "HEAD", "MERGE_HEAD"]).string
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let files = try? await git.run(["ls-tree", "-r", "-z", "--name-only", base]).string
        else { return nil }
        let wanted = (title + ".md").precomposedStringWithCanonicalMapping
        let candidates = files.split(separator: "\0").map(String.init).filter {
            URL(fileURLWithPath: $0).lastPathComponent.precomposedStringWithCanonicalMapping == wanted
        }
        guard candidates.count == 1, let data = await git.show(candidates[0], at: base) else { return nil }
        return SceneFile.parse(id: id, text: String(decoding: data, as: UTF8.self))
    }

    /// Line (= paragraph) based three-way merge of two texts; markers where they collide.
    private func mergeText(base: String, ours: String, theirs: String) async throws -> (String, Bool) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zadur-merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = [("ours", ours), ("base", base), ("theirs", theirs)].map { name, text -> String in
            let file = folder.appendingPathComponent(name)
            try? Data(text.utf8).write(to: file)
            return file.path
        }
        let output = try await git.run(
            ["merge-file", "-p", "-L", "Hauptfassung", "-L", "Ursprung", "-L", "Experiment"] + files,
            allowedStatus: Set(0...127)
        )
        return (output.string, output.status == 0)
    }

    /// Places the writer still has to decide, during an adoption.
    public func currentConflicts() async throws -> [MergeConflict] {
        let output = try await git.run(["status", "--porcelain=v2", "-z", "--ignore-submodules=all"])
        var conflicts: [MergeConflict] = []
        for record in output.string.split(separator: "\0") where record.hasPrefix("u ") {
            let fields = record.split(separator: " ", maxSplits: 10)
            guard fields.count == 11 else { continue }
            let xy = String(fields[1]), path = String(fields[10])
            switch xy {
            case "DU": conflicts.append(MergeConflict(path: path, kind: .deletedInMain))
            case "UD": conflicts.append(MergeConflict(path: path, kind: .deletedInExperiment))
            case "DD":
                try await git.run(["rm", "--quiet", "--cached", "--ignore-unmatch", "--", path])
            default:
                let text = FileManager.default.contents(atPath: url.appendingPathComponent(path).path)
                    .map { String(decoding: $0, as: UTF8.self) }
                if let text, let segments = ConflictSegment.parse(text) {
                    conflicts.append(MergeConflict(path: path, kind: .text(segments)))
                } else {
                    conflicts.append(MergeConflict(path: path, kind: .whole))
                }
            }
        }
        return conflicts.sorted { $0.path < $1.path }
    }

    public func resolve(_ path: String, with resolution: ConflictResolution) async throws {
        switch resolution {
        case .text(let text):
            try Data(text.utf8).write(to: url.appendingPathComponent(path), options: .atomic)
            try await git.run(["add", "--", path])
        case .keep:
            try await git.run(["add", "--", path])
            // A scene that one side deleted comes back where the other one has it.
            if let id = MergeConflict(path: path, kind: .whole).sceneID, !manifest.sceneIDs.contains(id),
               let branch = await adoptionInProgress()?.branch
            {
                let (ours, theirs) = (await manifest(at: "HEAD"), await manifest(at: branch))
                try updateManifest { $0.putBack(id, ours: ours, theirs: theirs) }
                try await git.run(["add", "--", Manifest.fileName])
            }
        case .delete:
            try await git.run(["rm", "--quiet", "--force", "--", path])
        case .main:
            try await git.run(["checkout", "--ours", "--", path])
            try await git.run(["add", "--", path])
        case .experiment:
            try await git.run(["checkout", "--theirs", "--", path])
            try await git.run(["add", "--", path])
        }
    }

    /// Completes the adoption with one version that has both histories as parents.
    @discardableResult
    public func finishAdoption() async throws -> String {
        guard let info = await adoptionInProgress() else { throw ExperimentError.noSuchVersion("Übernahme") }
        guard try await currentConflicts().isEmpty else { throw ExperimentError.unresolvedConflicts }

        // Keep structure and files consistent: no entries for deleted scenes.
        try reload()
        let missing = (manifest.sceneIDs + manifest.pageSceneIDs).filter { !FileManager.default.fileExists(atPath: sceneURL($0).path) }
        if !missing.isEmpty {
            try updateManifest { manifest in missing.forEach { manifest.removeScene($0) } }
        }

        let tip = await git.resolve("MERGE_HEAD") ?? ""
        let message = info.fromServer
            ? "Mit dem Server zusammengeführt\n\nCrea-Words: \(totalWords())\nCrea-Merged-From: \(info.branch) \(tip)\n"
            : "Experiment „\(info.name)“ übernommen\n\nCrea-Words: \(totalWords())\nCrea-Adopted-From: \(info.branch) \(tip)\n"
        let identity = await git.identityArguments(fallbackName: manifest.authors.first ?? "Zadur")
        try await git.run(["add", "--all"])
        try await git.run(identity + ["commit", "--quiet", "--file=-"], input: Data(message.utf8))
        try? FileManager.default.removeItem(at: adoptionMarkerURL)
        try reload()
        return await git.headCommit() ?? ""
    }

    /// Cancels the adoption; the main version is exactly as before.
    public func abortAdoption() async throws {
        if await git.resolve("MERGE_HEAD") != nil {
            try await git.run(["merge", "--abort"])
        }
        try? FileManager.default.removeItem(at: adoptionMarkerURL)
        try reload()
    }

    /// Copies selected scenes from an experiment into the main version as one normal version.
    /// New scenes are placed where they are in the experiment, if that chapter exists.
    @discardableResult
    public func adoptScenes(_ ids: [String], from branch: String) async throws -> SaveResult? {
        guard await adoptionInProgress() == nil else { throw ExperimentError.adoptionInProgress }
        let main = await mainBranch()
        if await currentBranch() != main { try await switchTo(main) } else { _ = try await saveVersion() }

        let theirs = await manifest(at: branch)
        var titles: [String] = []
        for id in ids {
            guard let data = await git.show(Self.scenePath(id), at: branch) else { continue }
            try data.write(to: sceneURL(id), options: .atomic)
            titles.append(SceneFile.parse(id: id, text: String(decoding: data, as: UTF8.self)).displayTitle)
            guard !manifest.sceneIDs.contains(id) else { continue }
            try updateManifest { $0.place(id, like: theirs) }
        }
        let name = await displayName(ofBranch: branch)
        let tip = await git.resolve(branch) ?? ""
        return try await saveVersion(
            subject: "Aus Experiment „\(name)“ übernommen: " + Self.list(titles),
            extraTrailers: ["Crea-Adopted-From: \(branch) \(tip)"]
        )
    }
}
