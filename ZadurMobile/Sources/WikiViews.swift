import SwiftUI
import ZadurKit

/// The book's wiki, as the Mac's wiki window has it: entries by kind (figures, places, terms,
/// notes), search, and ＋ for a new one. An entry opens in the same stack.
struct WikiSheet: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var newKind: WikiKind?
    @State private var newName = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.wikiPath) {
            Group {
                if model.wiki.isEmpty {
                    ContentUnavailableView {
                        Label("Noch kein Wiki", systemImage: "text.book.closed")
                    } description: {
                        Text("Figuren, Orte, Begriffe und Notizen. Die Namen werden im Text unterstrichen; steht der Cursor auf einem, öffnet ihn die Leiste über der Tastatur. Neue Einträge mit ＋.")
                    }
                } else {
                    List {
                        ForEach(WikiKind.allCases) { kind in
                            let entries = filtered.filter { $0.kind == kind }
                            if !entries.isEmpty {
                                Section(kind.plural) {
                                    ForEach(entries) { entry in
                                        NavigationLink(value: entry.id) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(entry.title)
                                                if !entry.summary.isEmpty {
                                                    Text(entry.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .searchable(text: $search, prompt: "Suchen")
                }
            }
            .navigationTitle("Wiki")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fertig") { model.showsWiki = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(WikiKind.allCases) { kind in
                            Button(kind.newLabel + " …") {
                                newName = ""
                                newKind = kind
                            }
                        }
                    } label: {
                        Label("Neuer Eintrag", systemImage: "plus")
                    }
                    .disabled(model.changingFiles)
                }
            }
            .navigationDestination(for: String.self) { id in
                if let entry = model.wiki.first(where: { $0.id == id }) {
                    WikiEntryEditor(entry: entry).id(entry.id)
                } else {
                    ContentUnavailableView("Eintrag nicht mehr da", systemImage: "text.book.closed")
                }
            }
            .alert(newKind?.newLabel ?? "", isPresented: Binding(get: { newKind != nil }, set: { if !$0 { newKind = nil } }),
                   presenting: newKind) { kind in
                TextField("Name", text: $newName).autocorrectionDisabled()
                Button("Anlegen") { create(kind) }
                Button("Abbrechen", role: .cancel) {}
            } message: { kind in
                Text(kind == .note ? "Wie soll die Notiz heißen?" : "Unter diesem Namen erkennt Zadur den Eintrag im Text. Weitere Namen kannst du danach ergänzen.")
            }
        }
    }

    private func create(_ kind: WikiKind) {
        newKind = nil
        search = ""
        if let entry = model.createWiki(title: newName, kind: kind) { model.wikiPath.append(entry.id) }
    }

    private var filtered: [WikiEntry] {
        let term = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !term.isEmpty else { return model.wiki }
        return model.wiki.filter { entry in
            entry.names.contains { $0.lowercased().contains(term) } || entry.body.lowercased().contains(term)
        }
    }
}

/// One entry: name, kind, other names, facts, where it occurs, and its text. Saved a moment
/// after typing stops, and when it's left.
private struct WikiEntryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft: WikiEntry
    /// Facts with identities of their own: a fact's id is its name, so a list keyed by it would
    /// replace the row (and its text field) with every letter typed into the name.
    @State private var factRows: [EditableFact]
    @State private var aliasText: String
    @State private var notMeantText: String
    @State private var saveTask: Task<Void, Never>?
    @State private var confirmDelete = false
    @State private var mentions: [AppModel.Mention] = []

    init(entry: WikiEntry) {
        _draft = State(initialValue: entry)
        _factRows = State(initialValue: entry.facts.map { EditableFact(key: $0.key, value: $0.value) })
        _aliasText = State(initialValue: entry.aliases.joined(separator: ", "))
        _notMeantText = State(initialValue: entry.notMeant.joined(separator: ", "))
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.title)
                    .font(.title3)
                    .autocorrectionDisabled()
                Picker("Art", selection: $draft.kind) {
                    ForEach(WikiKind.allCases) { Text($0.label).tag($0) }
                }
            }
            // A note is mostly its text: that comes first.
            if draft.kind == .note { textSection }
            Section {
                LabeledContent("Andere Namen") {
                    TextField("Andere Namen", text: $aliasText, prompt: Text("Mara, die Kapitänin"))
                }
                .autocorrectionDisabled()
                LabeledContent("Nicht gemeint") {
                    TextField("Nicht gemeint", text: $notMeantText, prompt: Text("Andreas"))
                }
                .autocorrectionDisabled()
            } header: {
                Text("Namen im Text")
            } footer: {
                Text("Durch Kommas getrennt. Alle Namen werden im Text erkannt, auch mit Genitiv-s („Maras“). „Nicht gemeint“: Wörter, die wie der Name aussehen, aber jemand anderen meinen.")
            }
            Section {
                ForEach($factRows) { $row in
                    HStack {
                        TextField("Feld", text: $row.key).frame(maxWidth: 120)
                        TextField("Wert", text: $row.value)
                    }
                    .autocorrectionDisabled()
                }
                .onDelete { factRows.remove(atOffsets: $0) }
                Button("Fakt hinzufügen", systemImage: "plus") {
                    var key = "Neu"
                    var n = 2
                    while factRows.contains(where: { $0.key == key }) { key = "Neu \(n)"; n += 1 }
                    factRows.append(EditableFact(key: key, value: ""))
                }
            } header: {
                Text("Fakten")
            } footer: {
                Text("Mit [[Name]] verweist ein Wert auf einen anderen Eintrag. Zum Löschen nach links wischen.")
            }
            Section("Kommt vor in") {
                if mentions.isEmpty {
                    Text("In keiner Szene.").foregroundStyle(.secondary)
                } else {
                    ForEach(mentions) { mention in
                        Button {
                            saveNow()
                            model.open(mention, of: draft)
                        } label: {
                            HStack {
                                Text(mention.title).foregroundStyle(Color.primary)
                                Spacer()
                                Text("\(mention.count)×").foregroundStyle(Color.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            if draft.kind != .note { textSection }
            Section {
                Button("Eintrag löschen …", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(draft.title.isEmpty ? draft.kind.label : draft.title)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(model.changingFiles)
        .task(id: draft.names) { mentions = model.mentions(of: draft) }
        .onChange(of: draft) { scheduleSave() }
        .onChange(of: factRows) { draft.facts = factRows.map { Fact($0.key, $0.value) } }
        .onChange(of: aliasText) { draft.aliases = Self.list(aliasText) }
        .onChange(of: notMeantText) { draft.notMeant = Self.list(notMeantText) }
        .onChange(of: scenePhase) { if scenePhase != .active { saveNow() } }
        .onDisappear { saveNow() }
        .confirmationDialog("„\(draft.title)“ löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) {
                saveTask?.cancel()
                model.deleteWiki(draft)
            }
        } message: {
            Text(model.isSaved(wiki: draft)
                 ? "Der Eintrag verschwindet aus dem Wiki; im Verlauf bleibt er erhalten."
                 : "Der Eintrag ist noch in keiner Version gesichert und ist dann verloren.")
        }
    }

    private var textSection: some View {
        Section(draft.kind == .note ? "Text" : "Notizen") {
            TextField("", text: $draft.body, prompt: Text(draft.kind == .note ? "Notiz …" : "Was du über \(draft.title.isEmpty ? "den Eintrag" : draft.title) weißt …"), axis: .vertical)
                .font(.system(.body, design: .serif))
                .lineLimit(8...)
        }
    }

    private static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        // Not an entry deleted in the meantime: that would bring it back.
        guard model.wiki.contains(where: { $0.id == draft.id }) else { return }
        model.saveWiki(draft)
    }
}

/// A fact being edited: it keeps its identity while its name changes.
private struct EditableFact: Identifiable, Equatable {
    let id = UUID()
    var key: String
    var value: String
}

extension WikiKind {
    var newLabel: String {
        switch self {
        case .character: "Neue Figur"
        case .place: "Neuer Ort"
        case .term: "Neuer Begriff"
        case .note: "Neue Notiz"
        }
    }
}
