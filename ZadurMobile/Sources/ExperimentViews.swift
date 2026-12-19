import SwiftUI
import ZadurKit

/// The Mac's version menu (`VersionMenu`): which version of the book is open, experiments,
/// milestones. In the menu under the book's title, and behind the experiment's name at the foot
/// of the contents while one is open.
struct VersionMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // A picker, so the open version has its checkmark and the others line up with it.
        Picker("Fassung", selection: openVersion) {
            Text(BookVersions.mainVersionName).tag(model.mainBranch)
            ForEach(model.activeExperiments) { experiment in
                Text(experiment.name + (experiment.isAdopted ? " (übernommen)" : "")).tag(experiment.branch)
                    .disabled(!experiment.isZadurBook)
            }
        }
        .pickerStyle(.inline)
        // The milestone first: with several experiments, the menu's end is below its edge.
        Section {
            Button("Meilenstein setzen …", systemImage: "flag") { model.versionSheet = .milestone }
            Button("Neues Experiment …", systemImage: "flask") { model.versionSheet = .startExperiment }
            if let current = model.currentExperiment {
                Button("„\(current.name)“ übernehmen …", systemImage: "arrow.triangle.merge") { model.versionSheet = .adopt(current) }
                Button("„\(current.name)“ ablegen", systemImage: "archivebox") { Task { await model.shelve(current) } }
            }
            let others = model.activeExperiments.filter { $0.branch != model.branch && !$0.isAdopted }
            if !others.isEmpty {
                Menu("Experiment übernehmen", systemImage: "arrow.triangle.merge") {
                    ForEach(others) { experiment in
                        Button(experiment.name + " …") { model.versionSheet = .adopt(experiment) }
                    }
                }
            }
            let shelvable = model.activeExperiments.filter { $0.branch != model.branch }
            if !shelvable.isEmpty {
                Menu("Experiment ablegen", systemImage: "archivebox") {
                    ForEach(shelvable) { experiment in
                        Button(experiment.name + (experiment.isAdopted ? " (übernommen)" : "")) { Task { await model.shelve(experiment) } }
                    }
                }
            }
            if !model.shelvedExperiments.isEmpty {
                Menu("Abgelegte Experimente", systemImage: "tray.full") {
                    ForEach(model.shelvedExperiments) { experiment in
                        Button("„\(experiment.name)“ zurückholen") { Task { await model.unshelve(experiment) } }
                    }
                }
            }
        }
    }

    /// Choosing another version opens it (an experiment that isn't a book of Zadur's can't be).
    private var openVersion: Binding<String> {
        Binding {
            model.branch
        } set: { target in
            guard target != model.branch, model.experiments.first(where: { $0.branch == target })?.isZadurBook != false else { return }
            Task { await model.switchTo(target) }
        }
    }
}

/// The sheets the version menu opens.
struct VersionSheetView: View {
    let sheet: VersionSheet

    var body: some View {
        switch sheet {
        case .startExperiment: StartExperimentSheet()
        case .milestone: MilestoneSheet()
        case .adopt(let experiment): AdoptSheet(experiment: experiment)
        }
    }
}

// MARK: - Start an experiment

struct StartExperimentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var carryChanges = true
    @State private var hasChanges = false
    @FocusState private var nameFocused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("z. B. Kapitel 3 aus Maras Sicht"))
                        .focused($nameFocused)
                        .submitLabel(.go)
                        .onSubmit(start)
                } footer: {
                    Text("Ein Experiment ist eine eigene Fassung des Buchs. Was du dort schreibst, bleibt dort, bis du es übernimmst. Die \(model.branchName) bleibt unberührt.")
                }
                if hasChanges {
                    Section("Deine Änderungen seit der letzten Version") {
                        Picker("Änderungen", selection: $carryChanges) {
                            Text("ins Experiment mitnehmen").tag(true)
                            Text("vorher als Version der \(model.branchName) sichern").tag(false)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
            }
            .navigationTitle("Neues Experiment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Starten", action: start).disabled(trimmed.isEmpty) }
            }
            .task {
                hasChanges = await model.hasUnsavedChanges()
                nameFocused = true
            }
        }
    }

    private func start() {
        guard !trimmed.isEmpty else { return }
        let (name, carry) = (trimmed, carryChanges)
        dismiss()
        Task { await model.startExperiment(named: name, carryChanges: carry) }
    }
}

// MARK: - Milestone

struct MilestoneSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var note = ""
    @FocusState private var nameFocused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("z. B. An den Schreibclub geschickt"))
                        .focused($nameFocused)
                    TextField("Notiz (optional)", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                } footer: {
                    Text("Markiert den jetzigen Stand des Buchs, damit du ihn später wiederfindest, etwa die Fassung, die du dem Schreibclub gegeben hast. Was noch nicht gesichert ist, wird vorher als Version gesichert.")
                }
            }
            .navigationTitle("Meilenstein setzen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Setzen") {
                        let (name, note) = (trimmed, note)
                        dismiss()
                        Task { await model.setMilestone(name: name, note: note) }
                    }
                    .disabled(trimmed.isEmpty)
                }
            }
            .task { nameFocused = true }
        }
    }
}

// MARK: - Adopt: what the experiment changed, then all or some scenes

struct AdoptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let experiment: Experiment
    @State private var changes: ExperimentChanges?
    @State private var selected = Set<String>()

    private var chosenScenes: [String] {
        changes?.scenes.filter { selected.contains($0.id) && $0.kind != .removed }.map(\.id) ?? []
    }

    /// "Only these" makes sense while something is left out.
    private var isPartial: Bool {
        guard let changes else { return false }
        return !chosenScenes.isEmpty && !changes.scenes.allSatisfy { selected.contains($0.id) || $0.kind == .removed }
    }

    var body: some View {
        NavigationStack {
            List {
                if let changes {
                    if changes.isEmpty {
                        Text("Das Experiment enthält nichts, was die Hauptfassung nicht schon hat.")
                            .foregroundStyle(.secondary)
                    } else {
                        Section {
                            ForEach(changes.scenes) { change in
                                Toggle(isOn: Binding(
                                    get: { selected.contains(change.id) },
                                    set: { if $0 { selected.insert(change.id) } else { selected.remove(change.id) } }
                                )) {
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(change.title)
                                            Text(label(change.kind)).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if change.wordsDelta != 0 {
                                            Text(VersionMessage.signed(change.wordsDelta)).monospacedDigit().foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .disabled(change.kind == .removed || !experiment.isZadurBook)
                            }
                            if changes.structureChanged {
                                Label("Aufbau des Buchs (Reihenfolge, Kapitel)", systemImage: "list.bullet.indent")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(changes.otherFiles, id: \.self) { file in
                                Label(file, systemImage: "doc").foregroundStyle(.secondary)
                            }
                        } header: {
                            Text("Das hat das Experiment verändert")
                        } footer: {
                            if changes.mainChangedScenes > 0 {
                                Text("Die Hauptfassung hat seit Beginn des Experiments \(changes.mainChangedScenes == 1 ? "eine Szene" : "\(changes.mainChangedScenes) Szenen") geändert. Beim Übernehmen wird beides zusammengeführt. Wo beide dieselbe Stelle geändert haben, entscheidest du.")
                            }
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("„\(experiment.name)“ übernehmen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Alles übernehmen") {
                        dismiss()
                        Task { await model.adoptAll(experiment) }
                    }
                    .disabled(changes?.isEmpty ?? true)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Nur ausgewählte Szenen") {
                        let ids = chosenScenes
                        dismiss()
                        Task { await model.adoptScenes(ids, from: experiment) }
                    }
                    .disabled(!isPartial || !experiment.isZadurBook)
                }
            }
            .task {
                let loaded = await model.changes(in: experiment)
                changes = loaded ?? ExperimentChanges()
                selected = Set(loaded?.scenes.filter { $0.kind != .removed }.map(\.id) ?? [])
            }
        }
    }

    private func label(_ kind: ExperimentChanges.SceneChange.Kind) -> String {
        switch kind {
        case .added: "neu"
        case .edited: "bearbeitet"
        case .removed: "entfernt"
        }
    }
}
