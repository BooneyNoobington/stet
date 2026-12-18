import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import ZadurKit

// MARK: - Library: the books on this device as a shelf of covers

/// The books on this device, standing on shelves: the cover if a book has one, else a drawn
/// title page, as Finder shows a book on the Mac. Start a book or get one from a server with the
/// last two places on the shelf; the settings are behind the gear.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsNewBook = false
    @State private var showsSettings = false
    /// The book a cover is being chosen for, from Photos or Files.
    @State private var coverTarget: LocalBook?
    @State private var showsPhotos = false
    @State private var showsFiles = false
    @State private var photo: PhotosPickerItem?

    private var compact: Bool { sizeClass == .compact }
    private var margin: CGFloat { compact ? 20 : 32 }
    private var spacing: CGFloat { compact ? 18 : 28 }

    /// As many books in a row as fit at least `minimum` wide; at most `maximum` wide each.
    /// `width` is the screen's (the shelf's 4-point overhang on each side included).
    private func layout(width: CGFloat) -> (columns: Int, coverWidth: CGFloat) {
        let minimum: CGFloat = compact ? 96 : 150, maximum: CGFloat = compact ? 150 : 190
        let room = max(width - 2 * margin - 8, minimum)
        let columns = max(2, Int((room + spacing) / (minimum + spacing)))
        return (columns, min(maximum, (room - CGFloat(columns - 1) * spacing) / CGFloat(columns)))
    }

    var body: some View {
        @Bindable var model = model
        // The screen's width, not the shelves': measured outside the scroll view, so the books
        // can't change it.
        GeometryReader { geometry in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.localBooks.isEmpty {
                    Text("Ein Buch hat seine ganze Geschichte in sich: Jede Version, die du sicherst, bleibt erhalten, auch ohne Server. Einen Server kannst du jederzeit später verbinden.")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.bottom, 24)
                }
                let (columns, coverWidth) = layout(width: geometry.size.width)
                ForEach(Array(rows(columns: columns).enumerated()), id: \.offset) { _, row in
                    Shelf(items: row, coverWidth: coverWidth, spacing: spacing) { item in
                        place(item, coverWidth: coverWidth)
                    } caption: { item in
                        caption(item)
                    }
                    .padding(.bottom, compact ? 22 : 30)
                }
                if model.busy || !model.status.isEmpty {
                    StatusRow().font(.callout).foregroundStyle(.secondary)
                } else if !model.localBooks.isEmpty {
                    Text("Ein Buch lange drücken: Titelbild wählen oder Buch löschen.")
                        .font(.footnote).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        }
        .navigationTitle("Bücher")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSettings = true } label: { Label("Einstellungen", systemImage: "gearshape") }
            }
        }
        .sheet(isPresented: $showsNewBook) { NewBookSheet() }
        .sheet(isPresented: $showsSettings) { SettingsSheet() }
        .sheet(item: $model.serverTask) { ServerSheet(task: $0) }
        .photosPicker(isPresented: $showsPhotos, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item, let book = coverTarget else { return }
            photo = nil
            Task { await takeCover(from: item, for: book) }
        }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result, let book = coverTarget else { return }
            Task { await takeCover(from: url, for: book) }
        }
        .alert("Buch von diesem Gerät löschen?", isPresented: Binding(get: { model.deletion != nil }, set: { if !$0 { model.deletion = nil } }),
               presenting: model.deletion) { deletion in
            Button("Löschen", role: .destructive) { model.delete(deletion.url) }
            Button("Abbrechen", role: .cancel) {}
        } message: { deletion in
            let title = model.localBooks.first { $0.url == deletion.url }?.title ?? deletion.url.deletingPathExtension().lastPathComponent
            Text("„\(title)“: \(deletion.warning)")
        }
    }

    // MARK: What stands on the shelves

    enum Item: Hashable {
        case book(LocalBook)
        case newBook
        case load
    }

    private func rows(columns: Int) -> [[Item]] {
        let items = model.localBooks.map(Item.book) + [.newBook, .load]
        return stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
    }

    @ViewBuilder
    private func place(_ item: Item, coverWidth: CGFloat) -> some View {
        switch item {
        case .book(let book):
            Button { Task { await model.openBook(book.url) } } label: {
                BookCover(book: book, width: coverWidth)
            }
            .buttonStyle(.plain)
            .contextMenu { menu(for: book) }
            .accessibilityLabel(book.title)
            .disabled(model.busy)
        case .newBook:
            EmptyPlace(systemImage: "plus", width: coverWidth) { showsNewBook = true }
                .accessibilityLabel("Neues Buch")
                .disabled(model.busy)
        case .load:
            EmptyPlace(systemImage: "arrow.down", width: coverWidth) { model.serverTask = .load }
                .accessibilityLabel("Buch vom Server laden")
                .disabled(model.busy)
        }
    }

    @ViewBuilder
    private func caption(_ item: Item) -> some View {
        switch item {
        case .book(let book):
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.footnote.weight(.medium)).lineLimit(2)
                if !book.hasServer {
                    Text("Nur auf diesem \(AppModel.deviceName)").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                } else if let author = book.authors.first {
                    Text(author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        case .newBook:
            Text("Neues Buch …").font(.footnote).foregroundStyle(.tint)
        case .load:
            Text("Vom Server laden …").font(.footnote).foregroundStyle(.tint)
        }
    }

    @ViewBuilder
    private func menu(for book: LocalBook) -> some View {
        Button("Öffnen", systemImage: "book") { Task { await model.openBook(book.url) } }
        Section("Titelbild") {
            Button("Aus Fotos …", systemImage: "photo") { coverTarget = book; showsPhotos = true }
            Button("Aus Dateien …", systemImage: "folder") { coverTarget = book; showsFiles = true }
            if book.coverURL != nil {
                Button("Entfernen", systemImage: "xmark") { Task { await model.removeCover(of: book) } }
            }
        }
        Button("Löschen …", systemImage: "trash", role: .destructive) { Task { await model.askToDelete(book.url) } }
    }

    // MARK: A cover from Photos or Files

    /// Photos hands over the picture's data (often HEIC); it goes into a file for the cover code,
    /// which turns anything but JPEG and PNG into JPEG.
    private func takeCover(from item: PhotosPickerItem, for book: LocalBook) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Titelbild-\(UUID().uuidString).\(ext)")
        guard (try? data.write(to: file)) != nil else { return }
        await model.setCover(of: book, from: file)
        try? FileManager.default.removeItem(at: file)
    }

    /// A file from Files is only lent: it's copied before the cover code reads it.
    private func takeCover(from url: URL, for book: LocalBook) async {
        let lent = url.startAccessingSecurityScopedResource()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Titelbild-\(UUID().uuidString).\(url.pathExtension)")
        let copied = (try? FileManager.default.copyItem(at: url, to: file)) != nil
        if lent { url.stopAccessingSecurityScopedResource() }
        guard copied else { return }
        await model.setCover(of: book, from: file)
        try? FileManager.default.removeItem(at: file)
    }
}

// The shelf, the covers and the drawn title pages are shared with the Mac's start screen:
// Zadur/Sources/Bookshelf.swift.

extension LocalBook: ShelfBook {}

// MARK: - Settings

/// What used to stand under the books: who writes, spelling, text size, about, the log.
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    AuthorFields()
                } header: {
                    Text("Wer schreibt")
                } footer: {
                    Text("Steht in jeder Version, die du auf diesem Gerät sicherst. Am besten dasselbe wie auf dem Mac.")
                }

                Section {
                    Toggle("Unbekannte Wörter markieren", isOn: $model.checkSpelling)
                } header: {
                    Text("Rechtschreibung")
                } footer: {
                    Text("Mit den Wörterbüchern von iOS, in der Sprache des Buchs. Namen aus dem Wiki gelten als richtig, ebenso Wörter, die du für ein Buch erlaubst. Die reisen mit dem Buch und gelten auch auf dem Mac.")
                }

                Section {
                    NavigationLink("Signatur & Zeitstempel") { ProofSettingsView() }
                } footer: {
                    Text("Zeigt, dass dein Text von dir stammt und wann es ihn gab.")
                }

                TextSizeSection()

                AboutSection()

                LogSection()
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
        }
    }
}
