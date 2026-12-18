import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import ZadurKit

/// What the book details sheet edits in `manuscript.yaml`, as the Mac's Inspector ▸ Details ▸ Buch.
struct BookDetails: Equatable {
    var title: String
    /// Comma separated, as the fact fields.
    var authors: String
    var language: String
    var quotes: QuoteStyle
    var license: String?
    var rights: String
    var factFields: String

    init(_ manifest: Manifest) {
        title = manifest.title
        authors = manifest.authors.joined(separator: ", ")
        language = manifest.language
        quotes = manifest.quoteStyle
        license = manifest.license
        rights = manifest.rights ?? ""
        factFields = manifest.sceneFactFields.joined(separator: ", ")
    }

    /// Writes only what changed since `original`, so a sync in between keeps what it brought for
    /// everything else.
    func apply(to manifest: inout Manifest, since original: BookDetails) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title != original.title, !trimmed.isEmpty { manifest.title = trimmed }  // never empty: the shelf needs a name
        if authors != original.authors { manifest.authors = Manifest.list(authors) }
        let code = language.trimmingCharacters(in: .whitespacesAndNewlines)
        if language != original.language, !code.isEmpty { manifest.language = code }
        if quotes != original.quotes { manifest.quotes = quotes }
        if license != original.license { manifest.license = license }
        if rights != original.rights {
            manifest.rights = rights.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : rights
        }
        if factFields != original.factFields { manifest.sceneFactFields = Manifest.list(factFields) }
    }

    /// The languages the sheet offers; any other code can be typed.
    static let languages = ["de", "de-AT", "de-CH", "en", "en-GB", "en-US", "fr", "es", "it", "nl", "pt", "pl", "sv", "da"]

    /// "Deutsch (Österreich)"
    static func name(ofLanguage code: String) -> String {
        guard let name = Locale(identifier: "de").localizedString(forIdentifier: code), name != code else { return code }
        return name
    }
}

/// The book's own details: title, authors, language, quotation marks, licence, cover, fact
/// fields. Written a moment after typing stops.
struct BookDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// As read, or as last written.
    @State private var original: BookDetails?
    @State private var draft: BookDetails?
    @State private var saveTask: Task<Void, Never>?
    @State private var shelfBook: LocalBook?
    @State private var showsPhotos = false
    @State private var showsFiles = false
    @State private var asksForLanguage = false
    @State private var otherLanguage = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Group {
                if let draft = Binding($draft) { form(draft) }
            }
            .navigationTitle("Buch-Details")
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
        .onAppear {
            guard draft == nil else { return }
            original = model.readBookDetails()
            draft = original
            shelfBook = model.shelfBook
        }
        .onChange(of: draft) { old, new in
            // Choices are written at once (the question about the marks follows), typing after a moment.
            if old != nil, old?.quotes != new?.quotes || old?.license != new?.license { saveNow() } else { scheduleSave() }
        }
        .onChange(of: model.busy) {
            guard !model.busy else { return }
            saveNow()
            if draft == original, let fresh = model.readBookDetails() {
                original = fresh
                draft = fresh
            }
            shelfBook = model.shelfBook
        }
        .onChange(of: scenePhase) { if scenePhase != .active { saveNow() } }
        .onDisappear { saveNow() }
        .coverChooser(showsPhotos: $showsPhotos, showsFiles: $showsFiles) { await model.setOpenBookCover($0) }
        .alert(model.quoteConversion?.question ?? "", isPresented: Binding(get: { model.quoteConversion != nil }, set: { if !$0 { model.quoteConversion = nil } }),
               presenting: model.quoteConversion) { conversion in
            Button("Angleichen") { Task { await model.convertQuotes() } }
            Button(conversion.declining, role: .cancel) {}
        } message: { conversion in
            Text(conversion.explanation)
        }
        .alert("Sprache des Buchs", isPresented: $asksForLanguage) {
            TextField("Kürzel, z. B. de", text: $otherLanguage)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Übernehmen") {
                let code = otherLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty { draft?.language = code }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Das Kürzel der Sprache: de für Deutsch, en-GB für britisches Englisch, la für Latein.")
        }
    }

    private func form(_ draft: Binding<BookDetails>) -> some View {
        Form {
            Section {
                TextField("Titel", text: draft.title)
                TextField("Autor:in", text: draft.authors)
                    .textContentType(.name)
                    .autocorrectionDisabled()
            } header: {
                Text("Titel und Autor:in")
            } footer: {
                Text("Mehrere Namen durch Kommas getrennt.")
            }

            Section {
                Menu {
                    Picker("Sprache", selection: draft.language) {
                        let chosen = draft.wrappedValue.language
                        ForEach(BookDetails.languages + (BookDetails.languages.contains(chosen) ? [] : [chosen]), id: \.self) {
                            Text(BookDetails.name(ofLanguage: $0)).tag($0)
                        }
                    }
                    Button("Andere …") {
                        otherLanguage = draft.wrappedValue.language
                        asksForLanguage = true
                    }
                } label: {
                    choice("Sprache", BookDetails.name(ofLanguage: draft.wrappedValue.language))
                }
                Picker("Anführungszeichen", selection: draft.quotes) {
                    ForEach(QuoteStyle.allCases) { Text($0.label).tag($0) }
                }
                Button("Anführungszeichen angleichen …") {
                    saveNow()
                    Task { await model.offerQuoteConversion() }
                }
                StatusRow().font(.callout).foregroundStyle(.secondary)
            } header: {
                Text("Sprache")
            } footer: {
                Text("Getippte \" und ' werden zu diesen Zeichen. Vorhandene im ganzen Buch gleicht „Anführungszeichen angleichen“ an.")
            }

            Section {
                NavigationLink {
                    LicenseList(license: draft.license)
                } label: {
                    LabeledContent("Lizenz", value: BookLicense.label(draft.wrappedValue.license))
                }
                if let license = BookLicense.known(draft.wrappedValue.license) {
                    Link("Was \(license.short) erlaubt", destination: license.url(language: "de"))
                }
                TextField("Rechte", text: draft.rights, prompt: Text(rightsPrompt(draft.wrappedValue)), axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityLabel("Copyright-Vermerk")
            } header: {
                Text("Rechte")
            } footer: {
                Text("Was andere mit dem Buch tun dürfen: Ohne Lizenz behältst du alle Rechte. Darunter der Copyright-Vermerk im Impressum, Wort für Wort, gern über mehrere Zeilen (etwa für das Titelbild). Leer: der Vermerk in Grau.")
            }

            Section("Titelbild") {
                HStack(alignment: .center, spacing: 16) {
                    if let shelfBook { BookCover(book: shelfBook, width: 72) }
                    VStack(alignment: .leading, spacing: 12) {
                        Button("Aus Fotos …", systemImage: "photo") { showsPhotos = true }
                        Button("Aus Dateien …", systemImage: "folder") { showsFiles = true }
                        if shelfBook?.coverURL != nil {
                            Button("Entfernen", systemImage: "xmark", role: .destructive) { Task { await model.setOpenBookCover(nil) } }
                        }
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
            }

            Section {
                TextField("Felder", text: draft.factFields, axis: .vertical)
                    .lineLimit(1...3)
                    .autocorrectionDisabled()
            } header: {
                Text("Fakten-Felder")
            } footer: {
                Text("Die Felder, die jede Szene anbietet, durch Kommas getrennt, zum Beispiel Datum, Uhrzeit, Ort, Perspektive, Wetter.")
            }

            Section("Das Buch") {
                LabeledContent("Wörter", value: model.totalWords.formatted())
                LabeledContent("Server", value: model.serverAddress ?? "Nur auf diesem \(AppModel.deviceName)")
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    /// A row that opens a menu, looking like the pickers beside it.
    private func choice(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Color.primary)
            Spacer()
            Text(value).foregroundStyle(Color.secondary)
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(Color.secondary)
        }
    }

    /// What stands in the imprint when the field is empty, with the authors as typed.
    private func rightsPrompt(_ draft: BookDetails) -> String {
        let manifest = Manifest(title: draft.title, authors: Manifest.list(draft.authors), language: draft.language, year: model.bookYear)
        return manifest.rightsStatement(fallbackYear: Calendar.current.component(.year, from: Date()))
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
        if model.saveBookDetails(draft, since: original) { self.original = draft }
    }
}

/// The licences to choose from, each with what it allows.
private struct LicenseList: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var license: String?

    var body: some View {
        List {
            Section {
                row(nil, BookLicense.label(nil), "Niemand darf das Buch ohne dich weitergeben oder ändern.")
            }
            Section {
                ForEach(BookLicense.known) { row($0.id, $0.short, $0.german) }
                if let license, !BookLicense.known.contains(where: { $0.id == license }) {
                    row(license, BookLicense.label(license), "So steht es im Buch.")
                }
            } footer: {
                Text("Creative-Commons-Lizenzen erklärt creativecommons.org. Eine Lizenz lässt sich für Exemplare, die schon im Umlauf sind, nicht zurücknehmen.")
            }
        }
        .navigationTitle("Lizenz")
    }

    private func row(_ id: String?, _ title: String, _ explanation: String) -> some View {
        Button {
            license = id
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary)
                    Text(explanation).font(.footnote).foregroundStyle(Color.secondary)
                }
                Spacer()
                if license == id { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
        }
        .accessibilityAddTraits(license == id ? .isSelected : [])
    }
}

// MARK: - A cover from Photos or Files

extension View {
    /// Photos' and Files' pickers for a cover; `choose` gets the picture as a file of the app's own.
    func coverChooser(showsPhotos: Binding<Bool>, showsFiles: Binding<Bool>, choose: @escaping (URL) async -> Void) -> some View {
        modifier(CoverChooser(showsPhotos: showsPhotos, showsFiles: showsFiles, choose: choose))
    }
}

private struct CoverChooser: ViewModifier {
    @Binding var showsPhotos: Bool
    @Binding var showsFiles: Bool
    let choose: (URL) async -> Void
    @State private var photo: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $showsPhotos, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { await take(item) }
            }
            .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else { return }
                Task { await take(url) }
            }
    }

    /// Photos hands over the picture's data (often HEIC); it goes into a file for the cover code,
    /// which turns anything but JPEG and PNG into JPEG.
    private func take(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        let file = Self.temporaryFile(item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg")
        guard (try? data.write(to: file)) != nil else { return }
        await choose(file)
        try? FileManager.default.removeItem(at: file)
    }

    /// A file from Files is only lent: it's copied before the cover code reads it.
    private func take(_ url: URL) async {
        let lent = url.startAccessingSecurityScopedResource()
        let file = Self.temporaryFile(url.pathExtension)
        let copied = (try? FileManager.default.copyItem(at: url, to: file)) != nil
        if lent { url.stopAccessingSecurityScopedResource() }
        guard copied else { return }
        await choose(file)
        try? FileManager.default.removeItem(at: file)
    }

    private static func temporaryFile(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Titelbild-\(UUID().uuidString).\(ext)")
    }
}
