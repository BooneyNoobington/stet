import Foundation

// Experiments and milestones: the rules are ZadurKit's (Experiments.swift, shared with Zadur
// mobile); here the Mac's saving, its merges in the working tree and re-reading the book.

extension Book {
    public static let experimentPrefix = BookVersions.experimentPrefix
    public static let shelvedPrefix = BookVersions.shelvedPrefix
    public static let milestonePrefix = BookVersions.milestonePrefix

    // MARK: Branch basics

    /// The main version's branch (`main`, or `master` in older repositories).
    public func mainBranch() async -> String { await versions.mainBranch() }

    public func currentBranch() async -> String { await versions.currentBranch() }

    /// A branch-name-safe slug that keeps umlauts and case (see `Slug.make`).
    public static func slug(_ name: String) -> String { Slug.make(name) }

    /// The name the writer gave a branch (stored as its git description), or one derived from its slug.
    public func displayName(ofBranch branch: String) async -> String { await versions.displayName(ofBranch: branch) }

    /// Re-reads manuscript.yaml (after switching versions or merging).
    public func reload() throws {
        let yaml = try String(contentsOf: url.appendingPathComponent(Manifest.fileName), encoding: .utf8)
        replaceManifest(try Manifest.parse(yaml), yaml: yaml)
    }

    // MARK: Listing

    public func experiments() async -> [Experiment] { await versions.experiments() }

    // MARK: Starting, switching, shelving

    /// Starts an experiment from the current version. With `carryChanges`, unsaved changes move
    /// into the experiment; otherwise they are saved as a version where they are first.
    @discardableResult
    public func startExperiment(named name: String, carryChanges: Bool) async throws -> String {
        guard await git.resolve("MERGE_HEAD") == nil else { throw ExperimentError.adoptionInProgress }
        return try await versions.startExperiment(named: name, carryChanges: carryChanges) { _ = try await self.saveVersion() }
    }

    /// Saves pending changes as a version where they are, then opens `branch`.
    public func switchTo(_ branch: String) async throws {
        guard await git.resolve("MERGE_HEAD") == nil else { throw ExperimentError.adoptionInProgress }
        if try await versions.switchTo(branch, save: { _ = try await self.saveVersion() }) { try reload() }
    }

    /// Sets an experiment aside (`shelved/…`). Nothing is deleted.
    public func shelve(_ branch: String) async throws {
        if try await versions.shelve(branch, save: { _ = try await self.saveVersion() }) { try reload() }
    }

    /// Brings a shelved experiment back.
    public func unshelve(_ branch: String) async throws {
        try await versions.unshelve(branch)
    }

    // MARK: What an experiment changed

    public func changes(in branch: String) async throws -> ExperimentChanges {
        try await versions.changes(in: branch)
    }

    // MARK: Milestones

    public func milestones() async -> [Milestone] { await versions.milestones() }

    /// Marks the current version (saving pending changes first) with a milestone.
    @discardableResult
    public func setMilestone(name: String, note: String? = nil) async throws -> Milestone? {
        try await versions.setMilestone(name: name, note: note, fallbackName: manifest.authors.first ?? "Zadur") {
            _ = try await self.saveVersion()
        }
    }
}
