import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import ZadurKit

/// "Exportieren …": the book as a file, as the Mac's sheet does it. Then it can be looked at,
/// shared or put into Files.
struct ExportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ExportFormat") private var format = ExportFormat.pdfManuscript
    @AppStorage("ExportWordComments") private var wordComments = false
    @AppStorage("ExportSceneTitles") private var sceneTitles = false
    /// Starts with the book's quotation marks each time.
    @State private var quotes: ExportQuotes?
    @State private var isExporting = false
    @State private var problem: String?
    @State private var exported: ExportedFile?

    var body: some View {
        NavigationStack {
            Group {
                if let exported { ExportedView(exported: exported) } else { form }
            }
            .navigationTitle(exported == nil ? "Exportieren" : "Exportiert")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if exported == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() }.disabled(isExporting) }
                    ToolbarItem(placement: .confirmationAction) {
                        if isExporting { ProgressView() } else { Button("Exportieren", action: export).disabled(model.busy) }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Zurück") { exported = nil } }
                    ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(isExporting)
    }

    private var form: some View {
        Form {
            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            Section {
                Picker("Format", selection: $format) {
                    ForEach(BookExport.formats) { format in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(format.label)
                            Text(format.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(format)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Format")
            } footer: {
                Text("OpenDocument (.odt) gibt es auf dem Mac. LibreOffice öffnet auch die Word-Datei.")
            }
            Section {
                Picker("Anführungszeichen", selection: Binding(get: { quotes ?? model.defaultExportQuotes }, set: { quotes = $0 })) {
                    ForEach(ExportQuotes.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Szenentitel als Zwischenüberschriften", isOn: $sceneTitles)
                if format.supportsWordComments { Toggle("Kommentare und TODOs mitnehmen", isOn: $wordComments) }
            } footer: {
                Text((format.supportsWordComments && wordComments ? "Kommentare und TODOs werden Kommentare in Word." : "Kommentare und TODOs werden beim Export entfernt.")
                     + "\n\nExportiert wird die \(model.isOnExperiment ? "Fassung „\(model.branchName)“" : "Hauptfassung"). Ungesicherte Änderungen werden vorher als Version gesichert, und der Export bekommt eine Markierung im Verlauf. So weißt du später genau, welcher Text in dieser Datei steht.")
            }
        }
        .disabled(isExporting)
        .onAppear { if !BookExport.formats.contains(format) { format = .pdfManuscript } }
    }

    private func export() {
        var options = ExportOptions(format: format, quotes: quotes ?? model.defaultExportQuotes)
        options.commentsAsAnnotations = wordComments && format.supportsWordComments
        options.sceneTitles = sceneTitles
        isExporting = true
        problem = nil
        Task {
            exported = await model.export(options)
            if exported == nil { problem = model.isProblem ? model.status : "Zadur ist gerade noch mit etwas anderem beschäftigt. Versuch es gleich noch einmal." }
            isExporting = false
        }
    }
}

/// What to do with the file.
private struct ExportedView: View {
    @Environment(AppModel.self) private var model
    let exported: ExportedFile
    @State private var previewed: URL?
    @State private var choosesPlace = false
    @State private var message: String?
    @State private var stamps: [StampRecord] = []

    var body: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exported.file.lastPathComponent).font(.headline)
                        Text("\(exported.format.label), \(size)").font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } footer: {
                Text(exported.stamp.line + ". Im Verlauf markiert.")
            }
            Section {
                if QLPreviewController.canPreview(exported.file as NSURL) {
                    Button("Ansehen", systemImage: "eye") { previewed = exported.file }
                }
                ShareLink(item: exported.file) { Label("Teilen …", systemImage: "square.and.arrow.up") }
                Button("In Dateien sichern …", systemImage: "folder") { choosesPlace = true }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("Zadur hebt die Datei nicht auf. Teile oder sichere sie, bevor du dieses Fenster schließt."
                     + (exported.format == .epub ? " Zum Lesen teile sie mit der App „Bücher“." : ""))
            }
            if model.proofs.timestampsOn {
                Section { Label(stampLine, systemImage: "clock.badge.checkmark").foregroundStyle(.secondary) }
                if !stamps.isEmpty {
                    SaveProofSection(title: "Nachweis für diese Datei sichern …") { try await model.makeProof(forFile: exported.file) }
                }
            }
        }
        .quickLookPreview($previewed)
        .fileExporter(isPresented: $choosesPlace, document: ExportDocument(file: exported.file), contentType: exported.format.contentType,
                      defaultFilename: exported.file.lastPathComponent) { result in
            switch result {
            case .success(let place): message = "Gesichert als „\(place.lastPathComponent)“."
            case .failure(let error): message = error.localizedDescription
            }
        }
        .task(id: model.stamps.values.map(\.count).reduce(0, +)) { stamps = await model.stamps(forFile: exported.file) }
    }

    private var size: String {
        let bytes = (try? exported.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private var stampLine: String {
        if !stamps.isEmpty { return "Zeitstempel: " + stamps.map(\.authority).joined(separator: ", ") }
        return model.isStamping ? "Zeitstempel wird geholt …" : "Zeitstempel folgt, sobald ein Dienst erreichbar ist."
    }
}

extension ExportFormat {
    var contentType: UTType { UTType(filenameExtension: fileExtension) ?? .data }
}

/// The exported file for iOS's "save in Files".
private struct ExportDocument: FileDocument {
    static let readableContentTypes = BookExport.formats.map(\.contentType)
    let file: URL

    init(file: URL) { self.file = file }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }  // only ever written

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { try FileWrapper(url: file) }
}
