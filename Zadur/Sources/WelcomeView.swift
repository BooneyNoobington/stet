import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZadurCore

/// A book on the start screen's shelf, read from its manifest. A book that's no longer where it
/// was stays on the shelf, faded, until it's taken off: it may be on a disk that isn't connected.
struct ShelfEntry: ShelfBook, Hashable, Identifiable {
    let url: URL
    var title: String
    var authors: [String] = []
    var coverURL: URL?
    var coverDate: Date?
    var isMissing = false
    var id: URL { url }

    /// Reads only the manifest and the cover file's date: no git, nothing written.
    static func read(_ url: URL) -> ShelfEntry {
        let name = url.deletingPathExtension().lastPathComponent
        guard FileManager.default.fileExists(atPath: url.path) else { return ShelfEntry(url: url, title: name, isMissing: true) }
        let manifest = (try? Data(contentsOf: url.appendingPathComponent(Manifest.fileName)))
            .flatMap { try? Manifest.parse(String(decoding: $0, as: UTF8.self)) }
        var entry = ShelfEntry(url: url, title: manifest.map(\.title).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? name)
        entry.authors = manifest?.authors.filter { !$0.isEmpty } ?? []
        entry.coverURL = manifest.flatMap { CoverFile.url(in: url, manifest: $0) }
        entry.coverDate = entry.coverURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        return entry
    }
}

/// The start screen: the recently opened books on shelves, as Zadur mobile shows its library,
/// with places for a new book and one from a server; opening, importing and help below.
struct WelcomeView: View {
    @ObservedObject var model: AppModel
    /// The books on the shelf; nil: the recently opened ones. (The self-test brings its own, so
    /// its pictures never show the writer's books.)
    var books: [URL]? = nil
    @State private var entries: [ShelfEntry] = []
    @State private var hasRead = false
    /// The book a picture is being dragged over.
    @State private var dropTarget: URL?

    private static let spacing: CGFloat = 24
    private static let margin: CGFloat = 44

    enum Item: Hashable {
        case book(ShelfEntry)
        case newBook
        case fromServer
    }

    /// As many books in a row as fit at least `minimum` wide; at most `maximum` wide each.
    static func layout(width: CGFloat) -> (columns: Int, coverWidth: CGFloat) {
        let minimum: CGFloat = 124, maximum: CGFloat = 160
        let room = max(width - 2 * margin - 8, minimum)
        let columns = max(2, Int((room + spacing) / (minimum + spacing)))
        return (columns, min(maximum, (room - CGFloat(columns - 1) * spacing) / CGFloat(columns)))
    }

    /// A self-test never reads the writer's books, not even for the start screen it passes on
    /// the way to its own.
    private var urls: [URL] { books ?? (SelfTest.isRunning ? [] : model.recentBooks) }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.bottom, 30)
                    if hasRead {
                        if entries.isEmpty {
                            Text("Ein Buch hat seine ganze Geschichte in sich: Jede Version, die du sicherst, bleibt erhalten, auch ohne Server. Einen Server kannst du jederzeit später verbinden.")
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: 560, alignment: .leading)
                                .padding(.bottom, 24)
                        }
                        let (columns, coverWidth) = Self.layout(width: geometry.size.width)
                        ForEach(Array(rows(columns: columns).enumerated()), id: \.offset) { _, row in
                            Shelf(items: row, coverWidth: coverWidth, spacing: Self.spacing) { item in
                                place(item, coverWidth: coverWidth)
                            } caption: { item in
                                caption(item)
                            }
                            .padding(.bottom, 26)
                        }
                    }
                    footer.padding(.top, 4)
                }
                .padding(.horizontal, Self.margin)
                .padding(.top, 36)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: "\(urls.map(\.path).joined(separator: "\n"))#\(model.shelfRevision)") {
            let urls = self.urls
            entries = await Task.detached(priority: .userInitiated) { urls.map(ShelfEntry.read) }.value
            hasRead = true
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("Zadur")
                .font(.system(size: 40, weight: .regular, design: .serif))
            Text(AppModel.tagline)
                .font(.system(.title3, design: .serif).italic())
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !entries.isEmpty {
                Text("Rechtsklick auf ein Buch: Titelbild wählen, im Finder zeigen oder aus der Liste nehmen. Ein Bild auf ein Buch ziehen macht es zum Titelbild.")
                    .font(.footnote).foregroundStyle(.tertiary)
            }
            HStack(spacing: 12) {
                Button("Buch öffnen …") { model.showOpenPanel() }
                Button("Ordner importieren …") { model.showImportPanel() }
                Group {
                    Button("Beispielbuch ansehen") { Task { await model.openSampleBook() } }
                    Button("Einführung") { model.showWelcome = true }
                    Button("Hilfe") { model.openWindowAction?(id: "help") }
                }
                .buttonStyle(.link)
                .padding(.leading, 8)
            }
        }
    }

    // MARK: What stands on the shelves

    private func rows(columns: Int) -> [[Item]] {
        let items = entries.map(Item.book) + [.newBook, .fromServer]
        return stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
    }

    @ViewBuilder
    private func place(_ item: Item, coverWidth: CGFloat) -> some View {
        switch item {
        case .book(let entry):
            Button { Task { await model.open(entry.url) } } label: {
                BookCover(book: entry, width: coverWidth)
                    .opacity(entry.isMissing ? 0.35 : 1)
                    .overlay {
                        if dropTarget == entry.url {
                            RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 3)
                        }
                    }
            }
            .buttonStyle(.plain)
            .contextMenu { menu(for: entry) }
            .help(entry.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            .dropDestination(for: URL.self) { dropped, _ in
                guard !entry.isMissing, let image = dropped.first(where: Self.isImage) else { return false }
                model.setCover(ofBookAt: entry.url, from: image)
                return true
            } isTargeted: { targeted in
                if targeted { dropTarget = entry.url } else if dropTarget == entry.url { dropTarget = nil }
            }
            .accessibilityLabel(entry.title)
        case .newBook:
            EmptyPlace(systemImage: "plus", width: coverWidth) { model.showNewBookPanel() }
                .accessibilityLabel("Neues Buch")
        case .fromServer:
            EmptyPlace(systemImage: "arrow.down", width: coverWidth) { model.showCloneSheet = true }
                .accessibilityLabel("Vom Server holen")
        }
    }

    @ViewBuilder
    private func caption(_ item: Item) -> some View {
        switch item {
        case .book(let entry):
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.footnote.weight(.medium)).lineLimit(2)
                if entry.isMissing {
                    Text("Nicht gefunden").font(.caption2).foregroundStyle(.secondary)
                } else if let author = entry.authors.first {
                    Text(author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        case .newBook:
            Text("Neues Buch …").font(.footnote).foregroundStyle(.tint)
        case .fromServer:
            Text("Vom Server holen …").font(.footnote).foregroundStyle(.tint)
        }
    }

    @ViewBuilder
    private func menu(for entry: ShelfEntry) -> some View {
        if !entry.isMissing {
            Button("Öffnen") { Task { await model.open(entry.url) } }
            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            Divider()
            Button("Titelbild wählen …") { model.showCoverPanel(forBookAt: entry.url, title: entry.title) }
            if entry.coverURL != nil {
                Button("Titelbild entfernen") { model.removeCover(ofBookAt: entry.url) }
            }
            Divider()
        }
        Button("Aus der Liste entfernen") { model.removeFromShelf(entry.url) }
    }

    private static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }
}
