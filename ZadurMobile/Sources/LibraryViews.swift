import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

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
        .hostKeyAlert(active: model.serverTask == nil && !showsSettings)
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

/// One shelf: the books stand on a thin board, their titles below it, like labels.
private struct Shelf<Place: View, Caption: View>: View {
    let items: [LibraryView.Item]
    let coverWidth: CGFloat
    let spacing: CGFloat
    @ViewBuilder let place: (LibraryView.Item) -> Place
    @ViewBuilder let caption: (LibraryView.Item) -> Caption

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(items, id: \.self) { place($0).frame(width: coverWidth) }
            }
            .padding(.horizontal, 4)
            Board()
            HStack(alignment: .top, spacing: spacing) {
                ForEach(items, id: \.self) { caption($0).frame(width: coverWidth, alignment: .leading) }
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
    }

    /// A hairline with a soft shadow under it: just enough to see a shelf.
    private struct Board: View {
        var body: some View {
            VStack(spacing: 0) {
                Rectangle().fill(Color.primary.opacity(0.16)).frame(height: 1)
                LinearGradient(colors: [Color.primary.opacity(0.07), .clear], startPoint: .top, endPoint: .bottom).frame(height: 7)
            }
        }
    }
}

/// The two places at the end of the shelf: a dashed outline where a book would stand.
private struct EmptyPlace: View {
    let systemImage: String
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.05)))
                .overlay { Image(systemName: systemImage).font(.system(size: width * 0.2, weight: .light)).foregroundStyle(.tint) }
                .frame(width: width, height: width / BookCover.titlePageAspect)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - A book's cover

/// The cover, or a drawn title page when the book has none, with a hint of a spine on the left.
/// A cover keeps its own shape (within reason), so books of different heights stand side by side.
struct BookCover: View {
    /// The PDF book's page: 13.5 × 21 cm.
    static let titlePageAspect: CGFloat = 13.5 / 21

    let book: LocalBook
    let width: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var picture: CoverImages.Picture?

    private var aspect: CGFloat {
        guard book.coverURL != nil, let picture else { return Self.titlePageAspect }
        return CoverImages.shownAspect(picture.aspect)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let picture, book.coverURL != nil {
                Image(decorative: picture.image, scale: displayScale).resizable().interpolation(.high).scaledToFill()
            } else if book.coverURL == nil {
                TitlePage(title: book.title, author: book.authors.first)
            } else {
                Color.secondary.opacity(0.12)
            }
            Spine()
        }
        .frame(width: width, height: width / aspect)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 1.5, bottomLeadingRadius: 1.5, bottomTrailingRadius: 4, topTrailingRadius: 4))
        .overlay {
            UnevenRoundedRectangle(topLeadingRadius: 1.5, bottomLeadingRadius: 1.5, bottomTrailingRadius: 4, topTrailingRadius: 4)
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.10), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.13), radius: 7, x: 2, y: 4)
        // Read again when the place changes (turning the iPad, another number of books in a row).
        .task(id: "\(book.coverURL?.path ?? "")|\(book.coverDate?.timeIntervalSince1970 ?? 0)|\(CoverImages.pixels(width, displayScale))") {
            picture = await CoverImages.picture(book.coverURL, date: book.coverDate, width: width, scale: displayScale)
        }
    }

    /// Where the cover bends at the spine: a faint shadow and a highlight along the left edge.
    private struct Spine: View {
        var body: some View {
            GeometryReader { geometry in
                let w = geometry.size.width
                HStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .black.opacity(0.16), location: 0), .init(color: .white.opacity(0.12), location: 0.45),
                                           .init(color: .black.opacity(0.06), location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: max(3, w * 0.07))
                    Spacer(minLength: 0)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// The title page Finder shows on the Mac for a book without a cover (`ZadurArtwork`): the
/// title in a serif, the author in italics and Zadur's oxblood cursor, on paper. The paper's
/// tint comes from the title, so every device shows a book in the same colour, and a shelf of
/// new books isn't a row of the same blank.
struct TitlePage: View {
    let title: String
    let author: String?

    private static let ink = Color(red: 0.125, green: 0.105, blue: 0.085)
    private static let mutedInk = Color(red: 0.42, green: 0.39, blue: 0.35)
    private static let accent = Color(red: 0.655, green: 0.055, blue: 0.055)

    /// Paper: Zadur's own first, then a few quiet ones (sage, blue-grey, clay, lavender, ochre).
    static let papers: [(top: Color, bottom: Color)] = [
        (Color(red: 0.988, green: 0.949, blue: 0.898), Color(red: 0.957, green: 0.882, blue: 0.788)),
        (Color(red: 0.929, green: 0.945, blue: 0.906), Color(red: 0.843, green: 0.875, blue: 0.796)),
        (Color(red: 0.918, green: 0.937, blue: 0.953), Color(red: 0.812, green: 0.851, blue: 0.890)),
        (Color(red: 0.976, green: 0.929, blue: 0.914), Color(red: 0.918, green: 0.827, blue: 0.796)),
        (Color(red: 0.937, green: 0.929, blue: 0.957), Color(red: 0.855, green: 0.839, blue: 0.894)),
        (Color(red: 0.984, green: 0.949, blue: 0.867), Color(red: 0.929, green: 0.859, blue: 0.698)),
    ]

    /// The same paper for the same title, on every device and every start (FNV-1a, not Swift's
    /// `hashValue`, which changes from start to start).
    static func paperIndex(for title: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in title.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Int(hash % UInt32(papers.count))
    }

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            let paper = Self.papers[Self.paperIndex(for: title)]
            ZStack(alignment: .top) {
                LinearGradient(colors: [paper.top, paper.bottom], startPoint: .top, endPoint: .bottom)
                VStack(spacing: w * 0.06) {
                    Text(title)
                        .font(.system(size: w * 0.095, weight: .medium, design: .serif))
                        .foregroundStyle(Self.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .minimumScaleFactor(0.5)
                    if let author, !author.isEmpty {
                        Text(author)
                            .font(.system(size: w * 0.05, design: .serif).italic())
                            .foregroundStyle(Self.mutedInk)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
                .frame(width: w * 0.76)
                .padding(.top, h * 0.30)
                Rectangle()
                    .fill(Self.accent)
                    .frame(width: max(1, w * 0.11 * 0.0875), height: w * 0.11)
                    .position(x: w / 2, y: h * 0.91 - w * 0.055)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Covers, read for the place they have on the shelf and kept while the app runs (one size per
/// cover). A cover fills its place, cut at the sides or at the top and bottom where its shape
/// differs, so it's read with at least as many pixels as the place has on this screen, across and
/// down, and never with more than the picture has: sharp on an iPhone (3 pixels to the point) and
/// on an iPad (2), whatever the picture's shape.
@MainActor
enum CoverImages {
    struct Picture {
        let image: CGImage
        var aspect: CGFloat { CGFloat(image.width) / CGFloat(max(1, image.height)) }
    }

    private static var cache: [URL: (date: Date?, pixels: Int, picture: Picture)] = [:]

    /// The shape a cover gets on the shelf: its own, within limits, so books of different heights
    /// stand side by side.
    nonisolated static func shownAspect(_ aspect: CGFloat) -> CGFloat { min(0.8, max(0.55, aspect)) }

    /// A place's width in pixels.
    nonisolated static func pixels(_ width: CGFloat, _ scale: CGFloat) -> Int { Int((width * scale).rounded(.up)) }

    /// The cover for a place `width` points wide, on a screen with `scale` pixels to the point.
    static func picture(_ url: URL?, date: Date?, width: CGFloat, scale: CGFloat) async -> Picture? {
        guard let url, width > 0 else { return nil }
        let across = Self.pixels(width, scale)
        if let cached = cache[url], cached.date == date, cached.pixels == across { return cached.picture }
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let longSide = longSide(of: url, filling: CGFloat(across)) else { return nil }
            return CoverFile.image(from: url, maxPixels: longSide)
        }.value
        guard let image else { return nil }
        let picture = Picture(image: image)
        cache[url] = (date, across, picture)
        return picture
    }

    /// How many pixels the long side of the picture at `url` needs to fill a place `width` pixels
    /// wide and as high as `shownAspect` makes it; at most as many as the picture has. Read from
    /// the file's header, the picture itself isn't decoded for it.
    nonisolated static func longSide(of url: URL, filling width: CGFloat) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let stored = properties[kCGImagePropertyPixelWidth] as? Int, let storedHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              stored > 0, storedHeight > 0
        else { return nil }
        // A photo turned a quarter (orientations 5 to 8) has width and height swapped once upright.
        let turned = (properties[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        let across = CGFloat(turned ? storedHeight : stored), down = CGFloat(turned ? stored : storedHeight)
        let height = width / shownAspect(across / down)
        let fill = max(width / across, height / down)
        let long = max(across, down)
        return Int(min(long, (long * fill).rounded(.up)))
    }
}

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
