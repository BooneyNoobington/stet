import SwiftUI
import ZadurKit

/// What the details sheet edits: a scene's front matter, and its chapter's title and facts and
/// its part's facts (`manuscript.yaml`). Fact rows hold the book's fields, empty ones included.
struct Details: Equatable {
    var sceneID: String?
    var chapterID: String
    var sceneTitle = ""
    /// The scene's first words: what the contents list shows while it has no title.
    var opening = ""
    var status: SceneStatus?
    var synopsis = ""
    var sceneFacts: [Fact] = []
    var chapterTitle = ""
    var chapterFacts: [Fact] = []
    var partID: String?
    var partTitle = ""
    var partFacts: [Fact] = []

    /// The book's fields with these values, then the extra ones (as the Mac's inspector lists them).
    static func rows(_ fields: [String], _ facts: [Fact]) -> [Fact] {
        fields.map { key in Fact(key, facts.first { $0.key == key }?.value ?? "") } + facts.filter { !fields.contains($0.key) }
    }

    /// What a scene (or, without the chapter, a chapter) takes over for an empty field: the
    /// chapter's value, else the part's, as `Manifest.effectiveFacts` decides it.
    func inherited(_ key: String, includingChapter: Bool) -> String? {
        let layers = includingChapter ? [chapterFacts, partFacts] : [partFacts]
        for layer in layers {
            if let fact = layer.first(where: { $0.key == key && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }) {
                return fact.displayValue
            }
        }
        return nil
    }
}

extension MobileBook {
    /// A scene's details with its chapter's and part's, or a chapter's alone; nil if it's gone.
    func details(scene sceneID: String?, chapter chapterID: String) -> Details? {
        guard let chapter = manifest.chapter(withID: chapterID) else { return nil }
        var details = Details(sceneID: sceneID, chapterID: chapter.id)
        if let sceneID {
            guard manifest.sceneIDs.contains(sceneID), let scene = try? readScene(sceneID) else { return nil }
            details.sceneTitle = scene.title ?? ""
            details.opening = TextStats.opening(of: scene.body)
            details.status = scene.status
            details.synopsis = scene.synopsis ?? ""
            details.sceneFacts = manifest.factRows(for: scene)
        }
        details.chapterTitle = chapter.title
        details.chapterFacts = Details.rows(manifest.sceneFactFields, chapter.facts)
        if let part = manifest.part(containingChapter: chapter.id) {
            details.partID = part.id
            details.partTitle = part.title
            details.partFacts = Details.rows(manifest.sceneFactFields, part.facts)
        }
        return details
    }

    /// Writes only what changed between `original` and `draft`, onto the files as they are now,
    /// with the Mac's rules (`Manifest.setFact`, `Fact.setting`). So a sync in between keeps what
    /// it brought for everything else, and an untouched scene or manifest isn't written at all.
    func applyDetails(_ draft: Details, since original: Details) throws {
        func changed(_ new: [Fact], _ old: [Fact]) -> [Fact] {
            new.filter { fact in fact.value != (old.first { $0.key == fact.key }?.value ?? "") }
        }
        if let id = draft.sceneID, manifest.sceneIDs.contains(id) {
            var scene = try readScene(id)
            let before = scene
            if draft.sceneTitle != original.sceneTitle { scene.title = draft.sceneTitle.trimmingCharacters(in: .whitespacesAndNewlines) }
            if draft.status != original.status { scene.status = draft.status }
            if draft.synopsis != original.synopsis { scene.synopsis = draft.synopsis }
            for fact in changed(draft.sceneFacts, original.sceneFacts) {
                manifest.setFact(fact.key, to: fact.value, in: &scene)
            }
            if scene != before { try writeScene(scene) }
        }
        let title = draft.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let retitled = draft.chapterTitle != original.chapterTitle && !title.isEmpty  // never empty, as on the Mac
        let chapterFacts = changed(draft.chapterFacts, original.chapterFacts)
        let partFacts = changed(draft.partFacts, original.partFacts)
        guard retitled || !chapterFacts.isEmpty || !partFacts.isEmpty else { return }
        try updateManifest { manifest in
            manifest.updateChapter(draft.chapterID) { chapter in
                if retitled { chapter.title = title }
                for fact in chapterFacts { chapter.facts = Fact.setting(fact.key, to: fact.value, in: chapter.facts) }
            }
            if let partID = draft.partID, !partFacts.isEmpty {
                manifest.updatePart(partID) { part in
                    for fact in partFacts { part.facts = Fact.setting(fact.key, to: fact.value, in: part.facts) }
                }
            }
        }
    }
}

/// A scene's details, with its chapter and part below; or a chapter's alone. As the Mac's
/// Inspector ▸ Details, written a moment after typing stops.
struct DetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// As read, or as last written.
    @State private var original: Details?
    @State private var draft: Details?
    @State private var saveTask: Task<Void, Never>?
    @State private var addsField = false
    @State private var newField = ""
    /// The labels' column, so the values line up (and a long placeholder doesn't push its
    /// label onto a line of its own).
    @ScaledMetric(relativeTo: .body) private var labelWidth: CGFloat = 100

    init(details: Details?) {
        _original = State(initialValue: details)
        _draft = State(initialValue: details)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let draft = Binding($draft) {
                    form(draft)
                } else {
                    ContentUnavailableView("Nicht mehr im Buch", systemImage: "doc.questionmark")
                }
            }
            .navigationTitle(draft?.sceneID == nil ? "Kapitel" : "Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") {
                        saveNow()
                        dismiss()
                    }
                }
            }
        }
        .disabled(model.changingFiles)
        .onChange(of: draft) { scheduleSave() }
        // A sync or a version saved meanwhile: write what's waiting, then show the book as it is.
        .onChange(of: model.busy) {
            guard !model.busy, let target = draft.map({ AppModel.DetailsTarget(sceneID: $0.sceneID, chapterID: $0.chapterID) }) else { return }
            saveNow()
            if draft == original, let fresh = model.readDetails(target) {
                original = fresh
                draft = fresh
            }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { saveNow() } }
        .onDisappear { saveNow() }
        .alert("Neues Feld für diese Szene", isPresented: $addsField) {
            TextField("Name", text: $newField)
            Button("Hinzufügen") { addField() }
            Button("Abbrechen", role: .cancel) { newField = "" }
        } message: {
            Text("Es bleibt, sobald es einen Wert hat. Felder für alle Szenen legst du auf dem Mac beim Buch fest.")
        }
    }

    private func form(_ draft: Binding<Details>) -> some View {
        Form {
            if draft.wrappedValue.sceneID != nil {
                Section("Szene") {
                    row("Titel") {
                        TextField("Titel", text: draft.sceneTitle, prompt: Text(draft.wrappedValue.opening.isEmpty ? "Ohne Titel" : draft.wrappedValue.opening))
                    }
                    Picker("Status", selection: draft.status) {
                        Text("–").tag(SceneStatus?.none)
                        ForEach(SceneStatus.allCases) { Text($0.label).tag(SceneStatus?.some($0)) }
                    }
                    TextField("Zusammenfassung", text: draft.synopsis, prompt: Text("Zusammenfassung"), axis: .vertical)
                        .lineLimit(2...6)
                }
                Section {
                    ForEach(draft.sceneFacts) { $fact in
                        factRow($fact, inherited: draft.wrappedValue.inherited(fact.key, includingChapter: true))
                    }
                    Button("Feld hinzufügen …", systemImage: "plus") { addsField = true }
                } header: {
                    Text("Fakten")
                } footer: {
                    Text("Grau: was die Szene vom Kapitel oder Teil übernimmt, solange ihr Feld leer ist. Mit [[Name]] verweist ein Wert ins Wiki.")
                }
            }
            Section {
                row("Titel") {
                    TextField("Titel", text: draft.chapterTitle, prompt: Text("Kapitel"))
                }
                ForEach(draft.chapterFacts) { $fact in
                    factRow($fact, inherited: draft.wrappedValue.inherited(fact.key, includingChapter: false))
                }
            } header: {
                Text("Kapitel")
            } footer: {
                Text("Fakten des Kapitels gelten für alle seine Szenen, die selbst keine haben.")
            }
            if draft.wrappedValue.partID != nil {
                Section {
                    ForEach(draft.partFacts) { $fact in factRow($fact, inherited: nil) }
                } header: {
                    Text("Teil „\(draft.wrappedValue.partTitle)“")
                } footer: {
                    Text("Fakten des Teils gelten für alle seine Kapitel und Szenen, die selbst keine haben.")
                }
            }
        }
    }

    private func row(_ label: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).frame(minWidth: labelWidth, alignment: .leading)
            field()
        }
    }

    private func factRow(_ fact: Binding<Fact>, inherited: String?) -> some View {
        row(fact.wrappedValue.key) {
            HStack {
                TextField(fact.wrappedValue.key, text: fact.value, prompt: Text(inherited ?? "–"))
                if let entry = model.wikiEntry(for: fact.wrappedValue) {
                    Button {
                        saveNow()
                        model.wikiAfterDetails = entry.id
                        dismiss()
                    } label: {
                        Image(systemName: "text.book.closed")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("„\(entry.title)“ im Wiki öffnen")
                }
            }
        }
        .autocorrectionDisabled()
    }

    private func addField() {
        let key = newField.trimmingCharacters(in: .whitespaces)
        newField = ""
        guard !key.isEmpty, draft?.sceneFacts.contains(where: { $0.key == key }) == false else { return }
        draft?.sceneFacts.append(Fact(key, ""))
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    /// While git works on the book this waits; the change to `busy` saves it.
    private func saveNow() {
        saveTask?.cancel()
        guard let draft, let original, draft != original else { return }
        if model.saveDetails(draft, since: original) { self.original = draft }
    }
}

/// A scene's status as the Mac's navigator shows it.
struct StatusDot: View {
    let status: SceneStatus?

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(status?.label ?? "Ohne Status")
    }

    private var color: Color {
        switch status {
        case .draft: .orange.opacity(0.8)
        case .revised: .blue.opacity(0.75)
        case .done: .green.opacity(0.8)
        case nil: .secondary.opacity(0.35)
        }
    }
}
