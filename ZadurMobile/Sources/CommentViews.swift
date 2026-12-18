import SwiftUI
import ZadurKit

/// Every comment and TODO in the book, by scene in reading order, as the Mac's Notizen list
/// has them: a tap shows the passage, a swipe settles it ("Erledigt").
struct CommentsSheet: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "Alle", comments = "Kommentare", todos = "TODOs"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @State private var filter = Filter.all

    private var shown: [NoteItem] {
        model.notes.filter {
            switch filter {
            case .all: true
            case .comments: $0.kind == .comment
            case .todos: $0.kind == .todo
            }
        }
    }

    private var groups: [(sceneID: String, title: String, notes: [NoteItem])] {
        var result: [(sceneID: String, title: String, notes: [NoteItem])] = []
        for note in shown {
            if result.last?.sceneID == note.sceneID {
                result[result.count - 1].notes.append(note)
            } else {
                result.append((note.sceneID, note.sceneTitle, [note]))
            }
        }
        return result
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Zeigen", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    if let name = model.readerName {
                        VStack(alignment: .leading, spacing: 6) {
                            if model.markedOwnBook {
                                Text("Auf diesem \(AppModel.deviceName) als dein Buch markiert: deine Kommentare tragen keinen Namen.")
                                Button("Markierung aufheben") { model.setOwnBook(false) }
                            } else {
                                Text("Das Buch ist von \(model.bookAuthors), nicht von dir: deine Kommentare beginnen mit „@\(name):“, damit man sie erkennt. Deinen Namen findest du in der Bücherliste unter „Wer schreibt“. Schreibst du selbst als \(model.bookAuthors)?")
                                Button("Ja, es ist mein Buch") { model.setOwnBook(true) }
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.footnote)
                    }
                }
                Section {
                    Button {
                        model.feedbackAfterComments = true
                        model.showsComments = false
                    } label: {
                        HStack {
                            Label("Feedback", systemImage: "tray")
                            Spacer()
                            if model.openFeedbackCount > 0 { Text("\(model.openFeedbackCount) offen").foregroundStyle(Color.secondary) }
                        }
                    }
                    .accessibilityHint("Was Leserinnen und Leser zurückgegeben haben")
                }
                ForEach(groups, id: \.sceneID) { group in
                    Section(group.title) {
                        ForEach(group.notes) { note in
                            Button { model.open(note) } label: { CommentRow(note: note) }
                                .swipeActions(edge: .trailing) {
                                    Button { Task { await model.resolve(note) } } label: {
                                        if note.kind == .todo {
                                            Label("Erledigt", systemImage: "checkmark")
                                        } else {
                                            Label("Entfernen", systemImage: "trash")
                                        }
                                    }
                                    .tint(note.kind == .todo ? .green : .red)
                                }
                                .contextMenu {
                                    Button("Zur Stelle", systemImage: "text.viewfinder") { model.open(note) }
                                    Button(note.kind == .todo ? "Erledigt – aus dem Text entfernen" : "Kommentar entfernen",
                                           systemImage: note.kind == .todo ? "checkmark" : "trash") {
                                        Task { await model.resolve(note) }
                                    }
                                }
                        }
                    }
                }
            }
            .overlay {
                if shown.isEmpty {
                    ContentUnavailableView {
                        Label(filter == .todos ? "Keine TODOs" : "Keine Kommentare", systemImage: "text.bubble")
                    } description: {
                        Text("Die Sprechblase über der Tastatur fügt einen Kommentar ein, um markierten Text herum. Gedrückt halten für ein TODO.")
                    }
                }
            }
            .navigationTitle("Kommentare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fertig") { model.showsComments = false }
                }
            }
        }
    }
}

private struct CommentRow: View {
    let note: NoteItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: note.kind == .todo ? "checklist" : "text.bubble")
                .foregroundStyle(note.kind == .todo ? Color.red.opacity(0.8) : Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                if let author = note.author {
                    Text(author).font(.caption.weight(.semibold)).foregroundStyle(Color.secondary)
                }
                Text(note.text.isEmpty ? "…" : note.text)
                    .foregroundStyle(Color.primary)
                if let passage = note.highlighted, !passage.isEmpty {
                    Text("„\(passage)“")
                        .font(.footnote).italic()
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
