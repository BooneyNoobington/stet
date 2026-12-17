import XCTest
@testable import ZadurMobile
import ZadurKit

/// Experiments and milestones on the device, by ZadurKit's rules (as the Mac's ExperimentTests
/// and SyncTests check them there), with libgit2.
final class ExperimentTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("experimente-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A book with two scenes, saved.
    private func newBook(_ name: String = "Sommer") throws -> MobileBook {
        let book = try MobileBook.create(at: folder.appendingPathComponent("\(name).crea"), title: "Ein Sommer am See", author: author)
        let first = try XCTUnwrap(book.manifest.sceneIDs.first)
        try write(book, first, "Am Steg lag ein Boot.\n\nDas Wasser war still.\n")
        var second = try book.addScene(toChapter: XCTUnwrap(book.manifest.chapters.first?.id), after: first)
        second.title = "Gewitter"
        second.body = "Abends kam das Gewitter.\n"
        try book.writeScene(second)
        _ = try book.saveVersion(author: author)
        return book
    }

    private func write(_ book: MobileBook, _ id: String, _ text: String) throws {
        var scene = try book.readScene(id)
        scene.body = text
        try book.writeScene(scene)
    }

    private func text(_ book: MobileBook, _ index: Int) throws -> String {
        try book.readScene(book.manifest.sceneIDs[index]).body
    }

    private func save(_ book: MobileBook) -> () async throws -> Void {
        { _ = try book.saveVersion(author: self.author) }
    }

    func testStartSwitchShelveAndBringBack() async throws {
        let book = try newBook()
        let versions = book.versions(author: author)
        try write(book, book.manifest.sceneIDs[0], "Am Steg lag ein Boot.\n\nDas Wasser war unruhig.\n")

        // Unsaved changes go along into the experiment; the main version stays as it was.
        let branch = try await versions.startExperiment(named: "Maras Sicht", carryChanges: true, save: save(book))
        XCTAssertEqual(branch, "experiments/Maras-Sicht")
        let current = await versions.currentBranch()
        XCTAssertEqual(current, branch)
        XCTAssertTrue(try text(book, 0).contains("unruhig"), "the changes came along")
        let named = await versions.displayName(ofBranch: branch)
        XCTAssertEqual(named, "Maras Sicht")
        _ = try book.saveVersion(author: author)

        // Back to the main version: its own text, nothing unsaved.
        let switched = try await versions.switchTo("main", save: save(book))
        XCTAssertTrue(switched)
        try book.reload()
        XCTAssertTrue(try text(book, 0).contains("still"))
        XCTAssertEqual(try book.repository.changedPaths(), [])

        var experiments = await versions.experiments()
        XCTAssertEqual(experiments.map(\.name), ["Maras Sicht"])
        XCTAssertEqual(experiments.first?.ahead, 1)
        XCTAssertEqual(experiments.first?.behind, 0)
        XCTAssertEqual(experiments.first?.isZadurBook, true)

        // A second one with the same name gets a name of its own.
        let again = try await versions.startExperiment(named: "Maras Sicht", carryChanges: false, save: save(book))
        XCTAssertEqual(again, "experiments/Maras-Sicht-2")
        let fresh = await versions.experiments().first { $0.branch == again }
        XCTAssertEqual(fresh?.isAdopted, false, "only just started, nothing adopted")

        // Shelving the open one opens the main version; the description goes along.
        let moved = try await versions.shelve(again, save: save(book))
        XCTAssertTrue(moved)
        let afterShelving = await versions.currentBranch()
        XCTAssertEqual(afterShelving, "main")
        experiments = await versions.experiments()
        XCTAssertEqual(Set(experiments.map(\.branch)), ["experiments/Maras-Sicht", "shelved/Maras-Sicht-2"])
        XCTAssertEqual(experiments.first { $0.isShelved }?.name, "Maras Sicht")

        try await versions.unshelve("shelved/Maras-Sicht-2")
        experiments = await versions.experiments()
        XCTAssertEqual(Set(experiments.map(\.branch)), ["experiments/Maras-Sicht", "experiments/Maras-Sicht-2"])
    }

    func testMilestones() async throws {
        let book = try newBook()
        let versions = book.versions(author: author)
        try write(book, book.manifest.sceneIDs[1], "Abends kam das Gewitter. Es regnete.\n")
        let milestone = try await versions.setMilestone(name: "An den Club", note: "Für das Treffen im März.  \n# keine Notiz", fallbackName: "Zadur", save: save(book))
        XCTAssertEqual(milestone?.tag, "milestone/An-den-Club")
        XCTAssertEqual(milestone?.name, "An den Club")
        XCTAssertEqual(milestone?.note, "Für das Treffen im März.", "tidied as git tidies it")
        XCTAssertEqual(milestone?.commit, book.repository.headCommit, "after saving what was new")
        XCTAssertEqual(try book.repository.changedPaths(), [])
        XCTAssertEqual(try book.repository.log(limit: 1).first?.subject.contains("Gewitter"), true)

        let second = try await versions.setMilestone(name: "An den Club", fallbackName: "Zadur", save: save(book))
        XCTAssertEqual(second?.tag, "milestone/An-den-Club-2")
        let all = await versions.milestones()
        XCTAssertEqual(Set(all.map(\.tag)), ["milestone/An-den-Club", "milestone/An-den-Club-2"])
        XCTAssertTrue(all.allSatisfy { !$0.isExport })
    }

    /// Both changed different scenes: one version with both as parents, as on the Mac.
    func testAdoptingAWholeExperiment() async throws {
        let book = try newBook()
        let versions = book.versions(author: author)
        let branch = try await versions.startExperiment(named: "Anderes Ende", carryChanges: false, save: save(book))
        try write(book, book.manifest.sceneIDs[1], "Abends blieb das Gewitter aus.\n")
        _ = try book.saveVersion(author: author)
        let tip = try XCTUnwrap(book.repository.headCommit)
        try await versions.switchTo("main", save: save(book))
        try book.reload()
        try write(book, book.manifest.sceneIDs[0], "Am Steg lag ein altes Boot.\n\nDas Wasser war still.\n")
        _ = try book.saveVersion(author: author)

        let changes = try await versions.changes(in: branch)
        XCTAssertEqual(changes.scenes.map(\.title), ["Gewitter"])
        XCTAssertEqual(changes.scenes.first?.kind, .edited)
        XCTAssertEqual(changes.scenes.first?.wordsDelta, 1)
        XCTAssertEqual(changes.mainChangedScenes, 1)

        let merge = try XCTUnwrap(try book.adoption(of: branch, named: "Anderes Ende"))
        XCTAssertEqual(merge.conflicts, [])
        _ = try book.finish(merge, MergeDecisions(), author: author)
        XCTAssertTrue(try text(book, 0).contains("altes Boot"))
        XCTAssertTrue(try text(book, 1).contains("blieb das Gewitter aus"))
        let version = try XCTUnwrap(book.repository.log(limit: 1).first)
        XCTAssertEqual(version.parents.count, 2)
        XCTAssertEqual(version.subject, "Experiment „Anderes Ende“ übernommen")
        XCTAssertEqual(version.trailers["Adopted-From"], "\(branch) \(tip)")
        XCTAssertEqual(try book.repository.changedPaths(), [])

        let adopted = await versions.experiments().first
        XCTAssertEqual(adopted?.isAdopted, true)
        XCTAssertNil(try book.adoption(of: branch, named: "Anderes Ende"), "nothing new any more")
    }

    /// Both changed the same passage: the writer decides, with the main version and the experiment as the sides.
    func testAdoptingAsksWhereBothChangedThePassage() async throws {
        let book = try newBook()
        let versions = book.versions(author: author)
        let branch = try await versions.startExperiment(named: "Sturm", carryChanges: false, save: save(book))
        try write(book, book.manifest.sceneIDs[1], "Abends kam der Sturm.\n")
        _ = try book.saveVersion(author: author)
        try await versions.switchTo("main", save: save(book))
        try book.reload()
        try write(book, book.manifest.sceneIDs[1], "Abends kam der Regen.\n")
        _ = try book.saveVersion(author: author)

        let merge = try XCTUnwrap(try book.adoption(of: branch, named: "Sturm"))
        XCTAssertEqual(merge.conflicts.count, 1)
        XCTAssertEqual(merge.source, .experiment(branch: branch, name: "Sturm"))
        var decisions = MergeDecisions()
        if case .text(let segments) = merge.conflicts[0].kind, let index = segments.firstIndex(where: { if case .conflict = $0 { true } else { false } }) {
            decisions.passages[merge.conflicts[0].path] = [index: .experiment]
        }
        _ = try book.finish(merge, decisions, author: author)
        XCTAssertEqual(try text(book, 1), "Abends kam der Sturm.\n")
    }

    func testAdoptingSomeScenes() async throws {
        let book = try newBook()
        let versions = book.versions(author: author)
        let branch = try await versions.startExperiment(named: "Neue Szene", carryChanges: false, save: save(book))
        var added = try book.addScene(toChapter: XCTUnwrap(book.manifest.chapters.first?.id))
        added.title = "Nachts"
        added.body = "Nachts war es still.\n"
        try book.writeScene(added)
        try write(book, book.manifest.sceneIDs[1], "Abends blieb es ruhig.\n")
        _ = try book.saveVersion(author: author)
        try await versions.switchTo("main", save: save(book))
        try book.reload()

        let adoption = await versions.scenesToAdopt([added.id], from: branch)
        for (id, data) in adoption.scenes {
            try data.write(to: book.sceneURL(id), options: .atomic)
            if !book.manifest.sceneIDs.contains(id) { try book.updateManifest { $0.place(id, like: adoption.structure) } }
        }
        let saved = try XCTUnwrap(book.saveVersion(author: author, subject: adoption.subject, extraTrailers: adoption.trailers))
        XCTAssertTrue(saved.subject.hasPrefix("Aus Experiment „Neue Szene“ übernommen: „Nachts“"))
        XCTAssertEqual(book.manifest.sceneIDs.last, added.id, "where the experiment has it")
        XCTAssertTrue(try text(book, 1).contains("Gewitter"), "the other scene stays as it was")
        XCTAssertNotNil(try book.repository.log(limit: 1).first?.trailers["Adopted-From"])
    }

    /// Two devices and a server: experiments and milestones travel, a milestone set here
    /// survives fetching, and an experiment shelved on one device is shelved on the other.
    func testSyncCarriesExperimentsAndMilestones() async throws {
        let server = folder.appendingPathComponent("server.git")
        _ = try GitRepository.create(at: server, bare: true)
        let a = try newBook("A")
        try a.connect(to: server.path, author: author, credentials: GitCredentials())
        let va = a.versions(author: author)
        let branch = try await va.startExperiment(named: "Umbau", carryChanges: false, save: save(a))
        try write(a, a.manifest.sceneIDs[0], "Im Umbau.\n")
        try await va.switchTo("main", save: save(a))
        try a.reload()
        try await va.setMilestone(name: "Erste Fassung", fallbackName: "Zadur", save: save(a))
        // Fetching doesn't take the milestone that isn't on the server yet.
        try a.repository.fetch(context: RemoteContext(credentials: GitCredentials()))
        XCTAssertNotNil(a.repository.resolve("refs/tags/milestone/Erste-Fassung"))

        let sent = try await a.sync(author: author, credentials: GitCredentials())
        XCTAssertTrue(sent.pushed)
        let there = try GitRepository.open(server)
        XCTAssertEqual(there.resolve("refs/heads/\(branch)")?.hex, a.repository.resolve("refs/heads/\(branch)")?.hex)
        XCTAssertNotNil(there.resolve("refs/tags/milestone/Erste-Fassung"))

        // Another device loads the book: the experiment and the milestone are there.
        let place = folder.appendingPathComponent("B.crea")
        _ = try GitRepository.clone(from: server.path, to: place, context: RemoteContext(credentials: GitCredentials()))
        let b = try MobileBook(url: place)
        let vb = b.versions(author: author)
        let came = try await b.sync(author: author, credentials: GitCredentials())
        XCTAssertEqual(came.experiments.updated, [branch])
        XCTAssertFalse(came.pushed, "nothing new on this device")
        let onB = await vb.experiments()
        XCTAssertEqual(onB.map(\.name), ["Umbau"], "named after its branch (descriptions stay on their device)")
        let milestonesOnB = await vb.milestones()
        XCTAssertEqual(milestonesOnB.map(\.name), ["Erste Fassung"])

        // More in the experiment on A: B's copy moves forward.
        try await va.switchTo(branch, save: save(a))
        try a.reload()
        try write(a, a.manifest.sceneIDs[1], "Umgebaut.\n")
        _ = try await a.sync(author: author, credentials: GitCredentials())
        let forward = try await b.sync(author: author, credentials: GitCredentials())
        XCTAssertEqual(forward.experiments.updated, [branch])
        XCTAssertEqual(b.repository.resolve("refs/heads/\(branch)")?.hex, a.repository.resolve("refs/heads/\(branch)")?.hex)

        // Shelved on A: gone from the server under its old name, shelved on B too.
        try await va.shelve(branch, save: save(a))
        try a.reload()
        _ = try await a.sync(author: author, credentials: GitCredentials())
        XCTAssertNil(try GitRepository.open(server).resolve("refs/heads/\(branch)"))
        XCTAssertNotNil(try GitRepository.open(server).resolve("refs/heads/shelved/Umbau"))
        _ = try await b.sync(author: author, credentials: GitCredentials())
        let shelvedOnB = await vb.experiments()
        XCTAssertEqual(shelvedOnB.map(\.branch), ["shelved/Umbau"])
        XCTAssertNil(b.repository.resolve("refs/remotes/origin/\(branch)"), "the server's old name is gone here too")
    }

    /// While an experiment is open, a main version that both sides added to waits.
    func testTheMainVersionWaitsWhileAnExperimentIsOpen() async throws {
        let server = folder.appendingPathComponent("server.git")
        _ = try GitRepository.create(at: server, bare: true)
        let a = try newBook("A")
        try a.connect(to: server.path, author: author, credentials: GitCredentials())
        let place = folder.appendingPathComponent("B.crea")
        _ = try GitRepository.clone(from: server.path, to: place, context: RemoteContext(credentials: GitCredentials()))
        let b = try MobileBook(url: place)

        try write(a, a.manifest.sceneIDs[0], "Von A.\n")
        _ = try await a.sync(author: author, credentials: GitCredentials())
        try write(b, b.manifest.sceneIDs[1], "Von B.\n")
        _ = try b.saveVersion(author: author)
        let vb = b.versions(author: author)
        try await vb.startExperiment(named: "Nebenbei", carryChanges: false, save: save(b))
        let mainBefore = b.repository.resolve("refs/heads/main")?.hex

        let result = try await b.sync(author: author, credentials: GitCredentials())
        guard case .mainWaits = result.integration else { return XCTFail("\(result.integration)") }
        XCTAssertEqual(b.repository.resolve("refs/heads/main")?.hex, mainBefore, "untouched")
        let current = await vb.currentBranch()
        XCTAssertEqual(current, "experiments/Nebenbei")

        // In the main version, the next sync brings both together.
        try await vb.switchTo("main", save: save(b))
        try b.reload()
        let merged = try await b.sync(author: author, credentials: GitCredentials())
        guard case .merged = merged.integration else { return XCTFail("\(merged.integration)") }
        XCTAssertTrue(merged.pushed)
        XCTAssertEqual(try text(b, 0), "Von A.\n")
        XCTAssertEqual(try text(b, 1), "Von B.\n")
    }
}
