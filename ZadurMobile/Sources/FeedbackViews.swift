import PhotosUI
import QuickLook
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers
import ZadurKit

/// The feedback inbox, beside the text: what readers sent back, open entries first.
struct FeedbackInbox: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsNew = false
    @State private var choosesWord = false
    @State private var wordFile: LentFile?

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.feedbackPath) {
            List {
                section("Offen", model.feedback.filter { !$0.isDone })
                section("Erledigt", model.feedback.filter(\.isDone))
            }
            .overlay { if model.feedback.isEmpty { empty } }
            .navigationTitle("Feedback")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fertig") { model.showsFeedback = false } }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Neue Rückmeldung", systemImage: "plus") { newItems }
                }
            }
            .navigationDestination(for: String.self) { id in
                if let entry = model.feedback.first(where: { $0.id == id }) {
                    FeedbackDetail(entry: entry, showText: showText)
                } else {
                    ContentUnavailableView("Nicht mehr da", systemImage: "tray")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            // As a sheet, this covers the book's own message.
            if sizeClass == .compact, !model.status.isEmpty {
                Text(model.status).font(.footnote).padding(8).frame(maxWidth: .infinity).background(.bar)
            }
        }
        // Half up, the text above stays in view and can be read and typed in.
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { top in
            // Dragged up, the sheet covers the text anyway: no need to lay it out anew.
            if top > Self.windowHeight * 0.4 { model.feedbackTop = top }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .sheet(isPresented: $showsNew) { NewFeedbackSheet { open($0) } }
        .sheet(item: $wordFile) { file in WordImportSheet(file: file.url) { open($0) } }
        .fileImporter(isPresented: $choosesWord, allowedContentTypes: [UTType(filenameExtension: "docx") ?? .data]) { result in
            do {
                wordFile = LentFile(url: try LentFile.copy(try result.get()))
            } catch {
                model.say(error.localizedDescription, problem: true)
            }
        }
    }

    private func open(_ entry: FeedbackEntry) { model.feedbackPath = [entry.id] }

    private static var windowHeight: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.height }.max() ?? 0
    }

    /// On iPhone: lowers the sheet, so the text above can be seen. Asked of UIKit, because
    /// SwiftUI ignores `presentationDetents`' selection on the sheet an inspector becomes.
    private func showText() {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        for window in windows {
            var shown = window.rootViewController?.presentedViewController
            while let controller = shown {
                if let sheet = controller.sheetPresentationController, sheet.detents.contains(where: { $0.identifier == .medium }) {
                    sheet.animateChanges { sheet.selectedDetentIdentifier = .medium }
                }
                shown = controller.presentedViewController
            }
        }
    }

    @ViewBuilder private var newItems: some View {
        Button("Text oder Foto …", systemImage: "square.and.pencil") { showsNew = true }
        Button("Word-Datei mit Kommentaren …", systemImage: "doc.richtext") { choosesWord = true }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Noch kein Feedback", systemImage: "tray")
        } description: {
            Text("Halte hier fest, was dir Leserinnen und Leser zurückgeben: als Text, Foto vom Ausdruck oder Word-Datei mit Kommentaren.")
        } actions: {
            newItems
        }
    }

    @ViewBuilder private func section(_ title: String, _ entries: [FeedbackEntry]) -> some View {
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries) { entry in
                    NavigationLink(value: entry.id) { FeedbackRow(entry: entry) }
                        .swipeActions {
                            Button(entry.isDone ? "Wieder offen" : "Erledigt", systemImage: entry.isDone ? "arrow.uturn.backward" : "checkmark") {
                                model.setDone(!entry.isDone, entry)
                            }
                            .tint(.green)
                        }
                }
            }
        }
    }
}

/// A file from Files or Photos is only lent: a copy of the app's own, under its own name.
struct LentFile: Identifiable {
    let url: URL
    var id: URL { url }

    /// A place for a file called `name`, in a folder of its own.
    static func place(for name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Feedback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    static func copy(_ file: URL) throws -> URL {
        let lent = file.startAccessingSecurityScopedResource()
        defer { if lent { file.stopAccessingSecurityScopedResource() } }
        let target = try place(for: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: target)
        return target
    }

    static func remove(_ file: URL) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
}

private struct FeedbackRow: View {
    let entry: FeedbackEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.from.isEmpty ? "Ohne Namen" : entry.from).fontWeight(.semibold)
                Spacer()
                Text(entry.received.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            }
            if !entry.text.isEmpty { Text(entry.text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            HStack(spacing: 10) {
                if !entry.attachments.isEmpty {
                    Label("\(entry.attachments.count)", systemImage: "paperclip")
                        .accessibilityLabel(entry.attachments.count == 1 ? "1 Anhang" : "\(entry.attachments.count) Anhänge")
                }
                if !entry.wordComments.isEmpty {
                    let open = entry.openComments.count
                    Label(open == 0 ? "alle eingefügt" : open == 1 ? "1 Kommentar offen" : "\(open) Kommentare offen", systemImage: "text.bubble")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - One entry

private struct FeedbackDetail: View {
    @Environment(AppModel.self) private var model
    let entry: FeedbackEntry
    /// Lets the text be seen, where a comment has just gone.
    let showText: () -> Void
    @State private var selection = ""
    @State private var missing: Set<Int> = []
    @State private var isPlacing = false
    @State private var comparison: MobileBook.VersionText?
    @State private var preview: URL?
    @State private var confirmsDeletion = false

    /// The scene a comment at the cursor goes into.
    private var openScene: String? { model.selectedSceneID.map(model.contents.title(of:)) }

    var body: some View {
        List {
            Section {
                LabeledContent("Erhalten", value: entry.received.formatted(date: .long, time: .omitted))
                if let tag = entry.refersTo {
                    LabeledContent("Zu", value: model.milestoneLabel(tag))
                    Button("Mit jener Fassung vergleichen", systemImage: "arrow.left.arrow.right") {
                        Task { comparison = await model.versionRead(for: entry) }
                    }
                    .disabled(openScene == nil || model.busy)
                }
                Toggle("Erledigt", isOn: Binding(get: { entry.isDone }, set: { model.setDone($0, entry) }))
            } footer: {
                if entry.refersTo != nil, let openScene {
                    Text("Der Vergleich zeigt, was sich in „\(openScene)“ seit der Fassung geändert hat, die gelesen wurde.")
                }
            }

            if !entry.text.isEmpty {
                Section {
                    SelectableText(text: entry.text, selection: $selection, insert: insert)
                    Button("Markiertes als Kommentar einfügen", systemImage: "text.bubble") { insert(selection) }
                        .disabled(openScene == nil || selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text(openScene.map { "Markiere oben etwas: Es kommt als Kommentar in „\($0)“, an die Schreibmarke oder um den dort markierten Text." }
                         ?? "Öffne eine Szene, um daraus Kommentare im Text zu machen.")
                }
            }

            if !entry.attachments.isEmpty {
                Section("Anhänge") {
                    ForEach(entry.attachments, id: \.self) { path in
                        AttachmentRow(name: FeedbackFolder.displayName(ofAttachment: path, in: entry), file: model.attachment(path)) { preview = $0 }
                    }
                }
            }

            if !entry.wordComments.isEmpty {
                Section {
                    if entry.openComments.count > 1 {
                        Button { place(entry.wordComments.indices.filter { !entry.wordComments[$0].placed }) } label: {
                            HStack {
                                Label("Alle an ihre Stelle", systemImage: "text.insert")
                                Spacer()
                                if isPlacing { ProgressView() }
                            }
                        }
                        .disabled(isPlacing || model.busy)
                    }
                    ForEach(entry.wordComments.indices, id: \.self) { comment($0) }
                } header: {
                    Text("Kommentare aus Word")
                }
            }

            Section {
                Button("Rückmeldung löschen …", role: .destructive) { confirmsDeletion = true }
            }
        }
        .navigationTitle(entry.from.isEmpty ? "Ohne Namen" : entry.from)
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($preview)
        .sheet(item: $comparison) { version in
            NavigationStack {
                SceneVersionView(version: version, current: model.sceneHistory?.current ?? "") { comparison = nil }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fertig") { comparison = nil } } }
            }
        }
        .confirmationDialog("Rückmeldung löschen?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) { model.deleteFeedback(entry) }
        } message: {
            Text(model.isSaved(feedback: entry)
                 ? "Die Rückmeldung und ihre Anhänge verschwinden aus dem Buch. Im Verlauf bleiben sie erhalten."
                 : "Die Rückmeldung ist noch in keiner Version gesichert und ist dann mit ihren Anhängen verloren.")
        }
    }

    private func insert(_ text: String) {
        selection = ""  // so a second tap doesn't insert it again
        Task { if await model.insertComment(text, from: entry.from) { showText() } }
    }

    private func place(_ comments: [Int]) {
        isPlacing = true
        Task {
            if let notFound = await model.place(comments, of: entry) {
                missing = missing.subtracting(comments).union(notFound)
                if comments.count == 1, notFound.isEmpty { showText() }
            }
            isPlacing = false
        }
    }

    private func comment(_ index: Int) -> some View {
        let comment = entry.wordComments[index]
        return VStack(alignment: .leading, spacing: 6) {
            if !comment.author.isEmpty { Text(comment.author).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            Text(comment.text)
            if !comment.anchor.isEmpty { Text("„\(comment.anchor)“").font(.footnote).italic().foregroundStyle(.secondary).lineLimit(3) }
            if comment.placed {
                Label("Steht im Text", systemImage: "checkmark").font(.footnote).foregroundStyle(.green)
            } else {
                if missing.contains(index) {
                    Text("Die Stelle gibt es so nicht mehr. Setz den Kommentar an die Schreibmarke.").font(.footnote).foregroundStyle(.orange)
                }
                HStack {
                    if !comment.anchor.isEmpty { Button("An die Stelle") { place([index]) } }
                    Button("An die Schreibmarke") { Task { if await model.placeAtCursor(index, of: entry) { showText() } } }
                        .disabled(openScene == nil)
                }
                .font(.footnote)
                .buttonStyle(.bordered)
                .disabled(isPlacing || model.busy)
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }
}

private struct AttachmentRow: View {
    let name: String
    /// Nil if it isn't there (or its path leads elsewhere).
    let file: URL?
    let open: (URL) -> Void
    @Environment(\.displayScale) private var scale
    @State private var thumbnail: UIImage?

    var body: some View {
        Button { if let file { open(file) } } label: {
            HStack(spacing: 10) {
                Group {
                    if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFit() } else { Image(systemName: file == nil ? "questionmark.folder" : "doc") }
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading) {
                    Text(name).lineLimit(2).foregroundStyle(Color.primary)
                    if file == nil { Text("Die Datei fehlt").font(.caption).foregroundStyle(Color.secondary) }
                }
            }
        }
        .disabled(file == nil)
        .task(id: file) {
            guard let file else { return }
            let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 40, height: 40), scale: scale, representationTypes: .thumbnail)
            thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
        }
    }
}

/// Text to read and select from; what's selected can go into the book as a comment, also from
/// the menu at the selection. (SwiftUI's own text doesn't tell what's selected.)
private struct SelectableText: UIViewRepresentable {
    let text: String
    @Binding var selection: String
    let insert: (String) -> Void

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        let body = UIFont.preferredFont(forTextStyle: .body)
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: UIFont(descriptor: body.fontDescriptor.withDesign(.serif) ?? body.fontDescriptor, size: 17))
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text }
        if selection.isEmpty, view.selectedRange.length > 0 { view.selectedRange = NSRange(location: 0, length: 0) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectableText
        init(_ parent: SelectableText) { self.parent = parent }

        func textViewDidChangeSelection(_ view: UITextView) {
            let selected = (view.text as NSString).substring(with: view.selectedRange)
            if selected != parent.selection { parent.selection = selected }
        }

        func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let selected = (view.text as NSString).substring(with: range)
            let insert = UIAction(title: "Als Kommentar einfügen", image: UIImage(systemName: "text.bubble")) { [parent] _ in parent.insert(selected) }
            return UIMenu(children: [insert] + suggestedActions)
        }
    }
}

// MARK: - New feedback

private struct NewFeedbackSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let created: (FeedbackEntry) -> Void
    @State private var from = ""
    @State private var received = Date()
    @State private var refersTo: String?
    @State private var text = ""
    @State private var attachments: [URL] = []
    @State private var showsPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var loadingPhotos = 0
    @State private var showsFiles = false
    @State private var problem: String?

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SenderField(from: $from)
                    DatePicker("Erhalten am", selection: $received, displayedComponents: .date)
                    ReferencePicker(selection: $refersTo)
                }
                Section("Was du zurückbekommen hast") {
                    TextEditor(text: $text).font(.system(.body, design: .serif)).frame(minHeight: 160)
                }
                Section {
                    ForEach(attachments, id: \.self) { Label($0.lastPathComponent, systemImage: "paperclip").lineLimit(1) }
                        .onDelete { offsets in
                            for index in offsets { LentFile.remove(attachments[index]) }
                            attachments.remove(atOffsets: offsets)
                        }
                    Button("Fotos …", systemImage: "photo") { showsPhotos = true }
                    Button("Dateien …", systemImage: "folder") { showsFiles = true }
                    if loadingPhotos > 0 { ProgressView() }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                } header: {
                    Text("Anhänge")
                } footer: {
                    Text("Zum Beispiel Fotos vom angemerkten Ausdruck. Der Ort der Aufnahme kommt nicht mit ins Buch.")
                }
            }
            .navigationTitle("Neue Rückmeldung")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen", action: close) }
                ToolbarItem(placement: .confirmationAction) { Button("Sichern", action: save).disabled(isEmpty || loadingPhotos > 0) }
            }
            .interactiveDismissDisabled(!isEmpty)
            .photosPicker(isPresented: $showsPhotos, selection: $photos, matching: .images)
            .onChange(of: photos) { _, chosen in
                guard !chosen.isEmpty else { return }
                photos = []
                Task { await take(chosen) }
            }
            .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                do { for file in try result.get() { attachments.append(try LentFile.copy(file)) } } catch { problem = error.localizedDescription }
            }
        }
        // Out here: the form itself appears again after choosing a version, which must stay chosen.
        .onAppear { refersTo = model.latestExportTag }
    }

    /// Photos often hands over HEIC at full size; JPEG of a size to read opens everywhere and
    /// keeps the book's history small.
    private func take(_ items: [PhotosPickerItem]) async {
        problem = nil
        loadingPhotos += items.count
        for item in items {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw CoverError.unreadable("Foto") }
                let original = try LentFile.place(for: "Foto." + (item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"))
                defer { LentFile.remove(original) }
                let number = attachments.filter { $0.lastPathComponent.hasPrefix("Foto ") }.count + 1
                let photo = try LentFile.place(for: "Foto \(number).jpg")
                try await Task.detached {
                    try data.write(to: original)
                    try CoverFile.jpeg(from: original, maxPixels: 2560).write(to: photo)
                }.value
                attachments.append(photo)
            } catch {
                problem = error.localizedDescription
            }
            loadingPhotos -= 1
        }
    }

    private func save() {
        guard let entry = model.addFeedback(from: from, received: received, refersTo: refersTo, text: text, attachments: attachments) else {
            problem = model.status
            return
        }
        close()
        created(entry)
    }

    private func close() {
        attachments.forEach(LentFile.remove)
        dismiss()
    }
}

/// Who sent it; names from earlier feedback to choose from.
private struct SenderField: View {
    @Environment(AppModel.self) private var model
    @Binding var from: String

    var body: some View {
        HStack {
            Text("Von").accessibilityHidden(true)
            TextField("Von", text: $from, prompt: Text("Name")).multilineTextAlignment(.trailing).textContentType(.name).autocorrectionDisabled()
            if !model.feedbackNames.isEmpty {
                Menu("Bekannte Namen", systemImage: "person.crop.circle") {
                    ForEach(model.feedbackNames, id: \.self) { name in Button(name) { from = name } }
                }
                .labelStyle(.iconOnly)
            }
        }
    }
}

/// Which export or milestone a piece of feedback is about.
private struct ReferencePicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String?

    var body: some View {
        if !model.milestones.isEmpty {
            Picker("Bezieht sich auf", selection: $selection) {
                Text("–").tag(String?.none)
                ForEach(model.milestones.sorted { $0.date > $1.date }) { milestone in
                    Text("\(milestone.name), \(milestone.date.formatted(date: .abbreviated, time: .omitted))").tag(String?.some(milestone.tag))
                }
            }
            .pickerStyle(.navigationLink)
        }
    }
}

// MARK: - A returned Word file

private struct WordImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let file: URL
    let created: (FeedbackEntry) -> Void
    @State private var comments: [WordComment]?
    @State private var problem: String?
    @State private var from = ""
    @State private var refersTo: String?
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(file.lastPathComponent, systemImage: "doc.richtext")
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let comments {
                        Text(summary(comments))
                    } else {
                        ProgressView()
                    }
                } footer: {
                    if comments?.isEmpty == false { Text("Danach kannst du sie einzeln oder alle auf einmal an ihre Stelle im heutigen Text setzen.") }
                }
                Section {
                    SenderField(from: $from)
                    ReferencePicker(selection: $refersTo)
                    TextField("Notiz (optional)", text: $note, axis: .vertical).lineLimit(2...6)
                }
            }
            .navigationTitle("Word-Datei")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen", action: close) }
                ToolbarItem(placement: .confirmationAction) { Button("Einlesen", action: save).disabled(comments == nil) }
            }
        }
        // Out here: the form itself appears again after choosing a version, which must stay chosen.
        .task {
            refersTo = model.latestExportTag
            do {
                let read = try await model.wordComments(in: file)
                comments = read
                // Who commented most has probably sent it.
                let counts = Dictionary(read.map { ($0.author, 1) }, uniquingKeysWith: +)
                if from.isEmpty { from = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "" }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func summary(_ comments: [WordComment]) -> String {
        guard !comments.isEmpty else { return "Die Datei enthält keine Kommentare. Sie wird trotzdem als Anhang abgelegt." }
        let names = Set(comments.map(\.author).filter { !$0.isEmpty }).sorted()
        return (comments.count == 1 ? "1 Kommentar" : "\(comments.count) Kommentare") + (names.isEmpty ? "" : " von \(CriticMarkup.authorsLine(names))")
    }

    private func save() {
        guard let comments else { return }
        guard let entry = model.addFeedback(from: from, received: Date(), refersTo: refersTo, text: note, attachments: [file], wordComments: comments) else {
            problem = model.status
            return
        }
        close()
        created(entry)
    }

    private func close() {
        LentFile.remove(file)
        dismiss()
    }
}
