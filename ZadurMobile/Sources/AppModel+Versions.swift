import Foundation
import ZadurKit

/// Which sheet of the version menu is open.
enum VersionSheet: Identifiable, Equatable {
    case startExperiment
    case milestone
    case adopt(Experiment)

    var id: String {
        switch self {
        case .startExperiment: "start"
        case .milestone: "milestone"
        case .adopt(let experiment): "adopt-\(experiment.branch)"
        }
    }
}

/// Experiments and milestones for the open book, as the Mac's version menu has them. The rules
/// are ZadurKit's (`BookVersions`, Experiments.swift); adopting a whole experiment merges in
/// memory (`BookMerge`), and what both sides changed goes to the same screen as a sync's.
extension AppModel {
    var isOnExperiment: Bool { branch != mainBranch }
    var activeExperiments: [Experiment] { experiments.filter { !$0.isShelved } }
    var shelvedExperiments: [Experiment] { experiments.filter(\.isShelved) }
    var currentExperiment: Experiment? { experiments.first { $0.branch == branch } }

    /// The writer's own milestone at a version (preferred), or an export's mark.
    func milestone(at commit: String) -> Milestone? {
        milestones.first { $0.commit == commit && !$0.isExport } ?? milestones.first { $0.commit == commit }
    }

    func refreshVersions() async {
        guard let book else { return }
        let versions = book.versions(author: author)
        mainBranch = await versions.mainBranch()
        branch = await versions.currentBranch()
        branchName = await versions.displayName(ofBranch: branch)
        experiments = await versions.experiments()
        milestones = await versions.milestones()
    }

    /// Whether anything is written since the last version (what's typed goes to disk first).
    func hasUnsavedChanges() async -> Bool {
        await persistEditor()
        guard let book else { return false }
        return (try? await background { try book.repository.changedPaths() })?.isEmpty == false
    }

    /// Saves pending work as a version where it is, with this device's writing minutes.
    private func saving(_ book: MobileBook) -> () async throws -> Void {
        let author = author
        return { [self] in
            let minutes = activeMinutes.count
            if try await background({ try book.saveVersion(author: author, activeMinutes: minutes) }) != nil {
                activeMinutes.removeAll()
            }
        }
    }

    // MARK: Starting, switching, shelving

    func startExperiment(named name: String, carryChanges: Bool) async {
        guard let book else { return }
        await persistEditor()
        await perform("Experiment starten") {
            try await book.versions(author: author).startExperiment(named: name, carryChanges: carryChanges, save: saving(book))
            try book.reload()
            try await show(book)
            sendByItself()
            status = "Experiment „\(branchName)“ gestartet. Die Hauptfassung bleibt, wie sie ist."
        }
    }

    /// Opens another version of the book (the main version, or an experiment), after saving
    /// what's new in this one.
    func switchTo(_ target: String) async {
        guard let book else { return }
        await persistEditor()
        await perform("Fassung wechseln") {
            if try await book.versions(author: author).switchTo(target, save: saving(book)) {
                try book.reload()
                try await show(book)
                sendByItself()
                status = isOnExperiment ? "Experiment „\(branchName)“ geöffnet." : "Hauptfassung geöffnet."
            }
        }
    }

    func shelve(_ experiment: Experiment) async {
        guard let book else { return }
        await persistEditor()
        await perform("Ablegen") {
            if try await book.versions(author: author).shelve(experiment.branch, save: saving(book)) { try book.reload() }
            try await show(book)
            sendByItself()
            status = "„\(experiment.name)“ abgelegt. Unter „Abgelegte Experimente“ lässt es sich zurückholen."
        }
    }

    func unshelve(_ experiment: Experiment) async {
        guard let book else { return }
        await perform("Zurückholen", keepsText: true) {
            try await book.versions(author: author).unshelve(experiment.branch)
            try await show(book)
            sendByItself()
            status = "„\(experiment.name)“ ist wieder da."
        }
    }

    // MARK: Adopting

    /// What an experiment changed since it started. For the open one, what's written since its
    /// last version is saved first (adopting would save it anyway), so the overview shows it.
    func changes(in experiment: Experiment) async -> ExperimentChanges? {
        guard let book else { return nil }
        if experiment.branch == branch, await hasUnsavedChanges() {
            try? await saving(book)()
            try? await show(book)
        }
        return try? await book.versions().changes(in: experiment.branch)
    }

    /// Opens the main version (saving first), for adopting into it.
    private func openMainVersion(_ book: MobileBook) async throws {
        let versions = book.versions(author: author)
        if try await versions.switchTo(await versions.mainBranch(), save: saving(book)) {
            try book.reload()
        } else {
            try await saving(book)()
        }
    }

    /// Brings everything from the experiment into the main version, by the Mac's merge rules.
    /// Where both changed the same place, the writer decides (`openMerge`).
    func adoptAll(_ experiment: Experiment) async {
        guard let book else { return }
        await persistEditor()
        await perform("Übernehmen") {
            try await openMainVersion(book)
            let merge = try await background { try book.adoption(of: experiment.branch, named: experiment.name) }
            guard let merge else {
                try await show(book)
                status = "Die Hauptfassung hat schon alles aus „\(experiment.name)“."
                return
            }
            if merge.conflicts.isEmpty {
                let author = author
                _ = try await background { try book.finish(merge, MergeDecisions(), author: author) }
                try await show(book)
                status = "Experiment „\(experiment.name)“ übernommen."
                versionSaved()
            } else {
                try await show(book)
                openMerge = OpenMerge(merge: merge, decisions: MergeNotes(book: book.url).decisions(for: merge) ?? MergeDecisions())
                status = ""
            }
        }
    }

    /// Copies some of an experiment's scenes into the main version as one version; a new scene
    /// goes where the experiment has it, if that chapter is there.
    func adoptScenes(_ ids: [String], from experiment: Experiment) async {
        guard let book else { return }
        await persistEditor()
        await perform("Übernehmen") {
            try await openMainVersion(book)
            let adoption = await book.versions().scenesToAdopt(ids, from: experiment.branch)
            let author = author
            let saved = try await background {
                for (id, data) in adoption.scenes {
                    try data.write(to: book.sceneURL(id), options: .atomic)
                    if !book.manifest.sceneIDs.contains(id) { try book.updateManifest { $0.place(id, like: adoption.structure) } }
                }
                return try book.saveVersion(author: author, subject: adoption.subject, extraTrailers: adoption.trailers)
            }
            try await show(book)
            status = saved.map { "Gesichert: \($0.subject)" } ?? "Die Hauptfassung hatte diese Szenen schon so."
            if saved != nil { versionSaved() }
        }
    }

    // MARK: Milestones

    func setMilestone(name: String, note: String) async {
        guard let book else { return }
        await persistEditor()
        await perform("Meilenstein setzen", keepsText: true) {
            let fallback = book.fallbackAuthor.name
            let milestone = try await book.versions(author: author).setMilestone(name: name, note: note, fallbackName: fallback, save: saving(book))
            try await show(book)
            status = "Meilenstein „\(milestone?.name ?? name)“ gesetzt." + (hasServer && !syncsByItself ? " „Abgleichen“ sendet ihn." : "")
            if milestone != nil { milestoneSet() }
        }
    }
}
