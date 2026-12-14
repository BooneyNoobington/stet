import SwiftUI

@main
struct ZadurMobileApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                #if targetEnvironment(simulator)
                .task { await model.runSpikeIfAsked() }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            // iOS may end an app in the background at any time: what's typed goes to disk first,
            // and into a snapshot.
            guard phase != .active else { return }
            let time = BackgroundTime("Szene sichern")
            Task {
                await model.takeSnapshot()  // writes it to disk first
                time.end()
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.bookTitle == nil {
            NavigationStack { LibraryView() }
        } else {
            BookView()
        }
    }
}

// MARK: - Library: the books on this device; start one, or get one from a server

/// Asks whether to take a server's new SSH key (`AppModel.changedHostKey`). On the view that
/// is in front: the library or the book, or the server or login sheet over them (`active`).
struct HostKeyAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    var active = true

    func body(content: Content) -> some View {
        content.alert("Anderer Schlüssel beim Server",
                      isPresented: Binding(get: { active && model.changedHostKey != nil }, set: { if !$0 { model.changedHostKey = nil } }),
                      presenting: model.changedHostKey) { changed in
            Button("Neuen Schlüssel annehmen", role: .destructive) { Task { await model.acceptChangedHostKey(changed) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { changed in
            Text(changed.explanation)
        }
    }
}

extension View {
    func hostKeyAlert(active: Bool = true) -> some View { modifier(HostKeyAlert(active: active)) }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var showsNewBook = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                ForEach(model.localBooks) { book in
                    Button {
                        Task { await model.openBook(book.url) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.name)
                            if !book.hasServer {
                                Text("Nur auf diesem \(AppModel.deviceName)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        // Not the destructive role: that takes the row away before the question.
                        Button("Löschen") { Task { await model.askToDelete(book.url) } }.tint(.red)
                    }
                }
                Button {
                    showsNewBook = true
                } label: {
                    Label("Neues Buch …", systemImage: "plus")
                }
                Button {
                    model.serverTask = .load
                } label: {
                    Label("Buch vom Server laden …", systemImage: "arrow.down.circle")
                }
                if model.serverTask == nil { StatusRow() }
            } header: {
                Text("Bücher")
            } footer: {
                if model.localBooks.isEmpty {
                    Text("Ein Buch hat seine ganze Geschichte in sich: Jede Version, die du sicherst, bleibt erhalten, auch ohne Server. Einen Server kannst du jederzeit später verbinden.")
                } else {
                    Text("Zum Löschen nach links wischen.")
                }
            }
            .disabled(model.busy)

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
        .navigationTitle("Zadur")
        .hostKeyAlert(active: model.serverTask == nil)
        .sheet(isPresented: $showsNewBook) { NewBookSheet() }
        .sheet(item: $model.serverTask) { ServerSheet(task: $0) }
        .alert("Buch von diesem Gerät löschen?", isPresented: Binding(get: { model.deletion != nil }, set: { if !$0 { model.deletion = nil } }),
               presenting: model.deletion) { deletion in
            Button("Löschen", role: .destructive) { model.delete(deletion.url) }
            Button("Abbrechen", role: .cancel) {}
        } message: { deletion in
            Text("„\(deletion.url.deletingPathExtension().lastPathComponent)“: \(deletion.warning)")
        }
    }
}

/// A title, and who writes if the app doesn't know yet: all a new book needs.
struct NewBookSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    /// Decided once, so the fields don't vanish while the name is typed.
    @State private var asksForAuthor = false
    @FocusState private var titleFocused: Bool

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Titel", text: $title)
                        .focused($titleFocused)
                        .submitLabel(.done)
                        .onSubmit(create)
                } footer: {
                    Text("Das Buch liegt auf diesem \(AppModel.deviceName), mit seiner ganzen Geschichte. Einen Server kannst du später verbinden.")
                }
                if asksForAuthor {
                    Section {
                        AuthorFields()
                    } header: {
                        Text("Wer schreibt")
                    } footer: {
                        Text("Steht im Buch und in jeder Version, die du sicherst. Geht auch später.")
                    }
                }
            }
            .navigationTitle("Neues Buch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Anlegen", action: create).disabled(trimmedTitle.isEmpty) }
            }
            .onAppear {
                asksForAuthor = model.author == nil
                if asksForAuthor { model.askedForAuthor = true }
                titleFocused = true
            }
        }
    }

    private func create() {
        guard !trimmedTitle.isEmpty else { return }
        dismiss()
        Task { await model.createBook(title: trimmedTitle) }
    }
}

/// The server's address and how to log in there: to get a book from a server, or to give the
/// open book one. HTTPS takes a name and a password or token; SSH this device's key.
struct ServerSheet: View {
    @Environment(AppModel.self) private var model
    let task: ServerTask

    /// An SSH address: `ssh://…` or git's short form `git@server:ich/buch.git`.
    static func isSSH(_ address: String) -> Bool {
        let address = address.trimmingCharacters(in: .whitespaces).lowercased()
        return address.hasPrefix("ssh://") || (!address.contains("://") && address.contains("@") && address.contains(":"))
    }

    var body: some View {
        @Bindable var model = model
        let server = ServerLogins.server(of: model.address)
        NavigationStack {
            Form {
                Section {
                    TextField("Adresse", text: $model.address, prompt: Text("https://server/ich/buch.git"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } footer: {
                    switch task {
                    case .load:
                        Text("Die Adresse, die dein Server zum Klonen anzeigt, mit https:// oder für SSH. Ein Buch, das schon auf diesem Gerät ist, wird nur geöffnet.")
                    case .connect:
                        Text("Lege auf dem Server ein leeres Repository an (in Gitea ohne README) und gib hier seine Adresse an. Das Buch geht mit seiner ganzen Geschichte dorthin; danach gleicht „Abgleichen“ es ab.")
                    }
                }

                if let server {
                    LoginFields(footer: server.secure
                        ? LoginFields.tokenHint + " Gilt für alle Bücher auf \(server.name)."
                        : "Ohne https gehen Name und Passwort unverschlüsselt durchs Netz: nur im eigenen Heimnetz.")
                }

                Section {
                    Button {
                        Task { task == .load ? await model.loadBook() : await model.connect() }
                    } label: {
                        Label(task == .load ? "Laden" : "Verbinden und senden", systemImage: task == .load ? "arrow.down.circle" : "arrow.up.circle")
                    }
                    .disabled(model.busy || model.address.trimmingCharacters(in: .whitespaces).isEmpty)
                    StatusRow()
                }

                if Self.isSSH(model.address) {
                    Section {
                        TextField("SSH-Benutzer (wenn nicht in der Adresse)", text: $model.sshUser)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text(model.publicKey)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button("Schlüssel kopieren") { UIPasteboard.general.string = model.publicKey }
                    } header: {
                        Text("SSH-Schlüssel dieses Geräts")
                    } footer: {
                        Text("Einmal beim Server eintragen (Gitea: Einstellungen › SSH-Schlüssel). Der private Teil bleibt im Schlüsselbund dieses Geräts. Läuft SSH nicht auf Port 22: ssh://git@server:2222/ich/buch.git.")
                    }
                }
            }
            .navigationTitle(task == .load ? "Vom Server laden" : "Mit Server verbinden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { model.serverTask = nil }.disabled(model.busy) }
            }
            .interactiveDismissDisabled(model.busy)
            .onAppear { model.fillLogin() }
            .hostKeyAlert()
        }
    }
}

/// Name and password or token for a server over HTTPS.
struct LoginFields: View {
    @Environment(AppModel.self) private var model
    static let tokenHint = "Statt des Passworts geht auch ein Zugriffstoken (Gitea: Einstellungen › Anwendungen), das in Repositorys schreiben darf. Beides bleibt im Schlüsselbund dieses Geräts."
    var header = "Anmeldung"
    let footer: String

    var body: some View {
        @Bindable var model = model
        Section {
            // Not .username/.password: iOS would offer to save the token in its Passwords app,
            // though Zadur keeps it itself. A one-time code is something iOS doesn't offer to save.
            TextField("Name", text: $model.loginName)
                .textContentType(.nickname)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Passwort oder Zugriffstoken", text: $model.loginPassword)
                .textContentType(.oneTimeCode)
        } header: {
            Text(header)
        } footer: {
            Text(footer)
        }
    }
}

/// The server wants a login before it syncs, or refused the one this device had.
struct LoginSheet: View {
    @Environment(AppModel.self) private var model
    let request: LoginRequest

    var body: some View {
        NavigationStack {
            Form {
                LoginFields(header: "Anmeldung bei \(request.server)", footer: LoginFields.tokenHint)
                Section {
                    Button {
                        let login = ServerLogin(name: model.loginName.trimmingCharacters(in: .whitespacesAndNewlines), password: model.loginPassword)
                        Task { await model.sync(login: login) }
                    } label: {
                        Label("Anmelden und abgleichen", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(model.busy || model.loginPassword.isEmpty)
                    StatusRow()
                }
            }
            .navigationTitle("Anmelden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { model.loginRequest = nil }.disabled(model.busy) }
            }
            .interactiveDismissDisabled(model.busy)
        }
    }
}

/// Name and e-mail for the versions made on this device.
struct AuthorFields: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TextField("Name", text: $model.authorName)
            .textContentType(.name)
            .autocorrectionDisabled()
        TextField("E-Mail", text: $model.authorEmail)
            .textContentType(.emailAddress)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }
}

/// Asked once, when a book is open and the app doesn't know yet who writes here.
struct AuthorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AuthorFields()
                } footer: {
                    Text("Steht in jeder Version, die du auf diesem Gerät sicherst.")
                }
                if let suggestion = model.suggestedAuthor, suggestion != model.author {
                    Section {
                        Button {
                            model.authorName = suggestion.name
                            model.authorEmail = suggestion.email
                        } label: {
                            VStack(alignment: .leading) {
                                Text(suggestion.name)
                                Text(suggestion.email).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Vorschlag")
                    } footer: {
                        Text("Aus der letzten Version dieses Buchs. Antippen, wenn du das bist.")
                    }
                }
            }
            .navigationTitle("Wer schreibt?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Später") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() }.disabled(model.author == nil) }
            }
        }
    }
}

/// What is happening, or how the last action ended.
struct StatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.busy || !model.status.isEmpty {
            HStack {
                if model.busy { ProgressView() }
                Text(model.status)
            }
        }
    }
}

/// The icon kit's two designs (Zadur-Icon-Kit): the z with a period, which is the app's icon,
/// or the plain z. iOS keeps the choice and says so itself when it changes.
/// How large the book's text is: iOS's own text size, made larger or smaller for Zadur.
struct TextSizeSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        @Bindable var model = model
        let percent = Int((model.textScale * 100).rounded())
        let size = WebEditor.fontSize(phone: UIDevice.current.userInterfaceIdiom == .phone,
                                      category: UIContentSizeCategory(dynamicTypeSize), scale: model.textScale)
        Section {
            HStack(spacing: 12) {
                Image(systemName: "textformat.size.smaller").accessibilityHidden(true)
                Slider(value: $model.textScale, in: AppModel.textScales, step: 0.1) {
                    Text("Textgröße im Buch")
                }
                .accessibilityValue(percent == 100 ? "wie iOS" : "\(percent) Prozent")
                Image(systemName: "textformat.size.larger").accessibilityHidden(true)
            }
            // Serif, as the editor writes.
            Text("Es war einmal ein Buch.")
                .font(.system(size: size, design: .serif))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .accessibilityHidden(true)
            if percent != 100 {
                Button("Wie iOS (statt \(percent) %)") { model.textScale = 1 }
            }
        } header: {
            Text("Textgröße im Buch")
        } footer: {
            Text("Folgt der Textgröße von iOS (Einstellungen › Anzeige & Helligkeit › Textgröße). Hier machst du den Text im Buch zusätzlich größer oder kleiner, beim Schreiben auch über den Titel der Szene.")
        }
    }
}

struct LogSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.log.isEmpty {
            Section("Protokoll (libgit2 \(LibGit2.version))") {
                ForEach(Array(model.log.prefix(30).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption.monospaced())
                }
            }
        }
    }
}

// MARK: - A book: table of contents and one scene

struct BookView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsVersions = false
    @State private var asksForAuthor = false
    @State private var deleting: SceneRow?

    /// iPhone: the contents list and the scene are never side by side.
    private var isCompact: Bool { sizeClass == .compact }

    @ToolbarContentBuilder private var bookActions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                Task { await model.saveVersion() }
            } label: {
                Label("Version sichern", systemImage: "checkmark.circle")
            }
            .disabled(model.busy)
            Button {
                Task { await model.sync() }
            } label: {
                if model.hasServer {
                    Label("Abgleichen", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    Label("Mit Server verbinden", systemImage: "arrow.up.circle")
                }
            }
            .disabled(model.busy)
            Button {
                showsVersions = true
            } label: {
                Label("Verlauf", systemImage: "clock")
            }
            .disabled(model.busy)
            Button {
                model.showWiki()
            } label: {
                Label("Wiki", systemImage: "text.book.closed")
            }
            .disabled(model.busy)
            Button {
                model.showComments()
            } label: {
                Label("Kommentare", systemImage: "text.bubble")
            }
            .disabled(model.busy)
            Button {
                if let id = model.selectedSceneID { Task { await model.showDetails(scene: id) } }
            } label: {
                Label("Details", systemImage: "info.circle")
            }
            .disabled(model.selectedSceneID == nil)
        }
    }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selectedSceneID) {
                ForEach(model.chapters) { chapter in
                    if let part = chapter.partTitle {
                        Text(part.uppercased()).font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    Section {
                        ForEach(chapter.scenes) { sceneRow($0, in: chapter) }
                            .onMove { model.moveScenes(inChapter: chapter.id, from: $0, to: $1) }
                            // A new order draws the chapter anew: otherwise the list moves the
                            // dragged row a second time and shows the old order.
                            .id(chapter.scenes.map(\.id))
                    } header: {
                        HStack {
                            Text(chapter.title)
                            Spacer()
                            Menu {
                                chapterMenu(chapter)
                            } label: {
                                Image(systemName: "ellipsis.circle").imageScale(.large).padding(.vertical, 4)
                            }
                            .accessibilityLabel("Kapitel „\(chapter.title)“")
                        }
                        .contextMenu { chapterMenu(chapter) }
                    }
                }
            }
            .navigationTitle(model.bookTitle ?? "")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Bücher") { Task { await model.closeBook() } }
                }
                if isCompact { bookActions }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text((model.totalWords == 1 ? "1 Wort" : "\(model.totalWords) Wörter") + (model.hasServer ? "" : " · nur auf diesem \(AppModel.deviceName)"))
                        .font(.footnote).foregroundStyle(.secondary)
                        .opacity(isCompact && !model.status.isEmpty ? 0 : 1)  // the message is in the same place
                    Spacer()
                    Menu {
                        Button("Neue Szene", systemImage: "doc.badge.plus") { model.addScene(after: model.selectedSceneID) }
                        Button("Neues Kapitel", systemImage: "folder.badge.plus") { model.addChapter(after: model.selectedChapterID) }
                    } label: {
                        Label("Neu", systemImage: "plus")
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.leading, 20).padding(.trailing, 8)
            }
            .disabled(model.busy)
        } detail: {
            Group {
                if let id = model.selectedSceneID {
                    SceneEditor(sceneID: id).id(id)
                } else {
                    ContentUnavailableView("Keine Szene", systemImage: "doc.text")
                }
            }
            .toolbar { bookActions }
        }
        // Not the editor while a version is saved: the keyboard would go away (git changing
        // the files locks the editor itself, see `changingFiles`).
        .onChange(of: model.revision, initial: true) {
            // Side by side, the first scene is open from the start; on iPhone the contents list is.
            if !isCompact, model.selectedSceneID == nil { model.selectedSceneID = model.firstSceneID }
        }
        .onAppear {
            // Once per run of the app is enough, "Später" included.
            asksForAuthor = model.author == nil && !model.askedForAuthor
            model.askedForAuthor = true
        }
        .alert(model.renaming?.kind == .chapter ? "Kapitel umbenennen" : "Szene umbenennen",
               isPresented: Binding(get: { model.renaming != nil }, set: { if !$0 { model.renaming = nil } })) {
            TextField("Titel", text: Binding(get: { model.renaming?.title ?? "" }, set: { model.renaming?.title = $0 }))
            Button("Umbenennen") { model.finishRenaming() }
            Button("Abbrechen", role: .cancel) { model.renaming = nil }
        } message: {
            if model.renaming?.kind == .scene {
                Text("Ohne Titel stehen die ersten Wörter der Szene im Inhaltsverzeichnis.")
            }
        }
        .confirmationDialog("„\(deleting?.title ?? "")“ löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { scene in
            Button("Szene löschen", role: .destructive) { model.deleteScene(scene.id, openingNext: !isCompact) }
        } message: { scene in
            Text(model.isSaved(scene: scene.id)
                 ? "Die Szene verschwindet aus dem Buch. Alle gesicherten Versionen bleiben im Verlauf erhalten."
                 : "Die Szene ist noch in keiner Version gesichert und ist dann verloren.")
        }
        .sheet(isPresented: $asksForAuthor) { AuthorSheet() }
        .sheet(item: $model.serverTask) { ServerSheet(task: $0) }
        .sheet(item: $model.loginRequest) { LoginSheet(request: $0) }
        // A changed key comes from SSH, which never asks for a login.
        .hostKeyAlert(active: model.serverTask == nil && model.loginRequest == nil)
        .fullScreenCover(isPresented: Binding(get: { model.openMerge != nil }, set: { _ in })) { MergeView() }
        .sheet(isPresented: $showsVersions) { VersionsSheet { showsVersions = false } }
        .sheet(isPresented: $model.showsWiki) { WikiSheet() }
        .sheet(isPresented: $model.showsComments) { CommentsSheet() }
        .sheet(item: $model.details, onDismiss: { model.detailsClosed() }) { DetailsSheet(details: model.readDetails($0)) }
        .overlay(alignment: .bottom) {
            if !model.status.isEmpty, model.serverTask == nil, model.loginRequest == nil {
                Text(model.status)
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
                    .allowsHitTesting(false)  // the "+" below stays usable
            }
        }
    }

    private func sceneRow(_ scene: SceneRow, in chapter: ChapterRow) -> some View {
        HStack {
            StatusDot(status: scene.status)
            Text(scene.title).lineLimit(1)
            Spacer()
            Text("\(scene.words)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .tag(scene.id)
        .contextMenu {
            Button("Details …", systemImage: "info.circle") { Task { await model.showDetails(scene: scene.id) } }
            Button("Szene umbenennen …", systemImage: "pencil") { model.startRenamingScene(scene.id) }
            Button("Neue Szene danach", systemImage: "doc.badge.plus") { model.addScene(toChapter: chapter.id, after: scene.id) }
            Menu("In Kapitel verschieben", systemImage: "arrow.turn.down.right") {
                ForEach(model.chapters) { target in
                    Button(target.title) { model.moveScene(scene.id, toChapter: target.id) }
                        .disabled(target.id == chapter.id)
                }
            }
            Divider()
            Button("Szene löschen …", systemImage: "trash", role: .destructive) { deleting = scene }
        }
        .swipeActions {
            // Not the destructive role: that takes the row away before the question.
            Button("Löschen") { deleting = scene }.tint(.red)
        }
    }

    /// The Mac's chapter menu.
    @ViewBuilder private func chapterMenu(_ chapter: ChapterRow) -> some View {
        let index = model.chapters.firstIndex { $0.id == chapter.id } ?? 0
        Button("Kapitel-Details …", systemImage: "info.circle") { model.showDetails(chapter: chapter.id) }
        Button("Kapitel umbenennen …", systemImage: "pencil") { model.startRenamingChapter(chapter.id) }
        Button("Neue Szene in diesem Kapitel", systemImage: "doc.badge.plus") { model.addScene(toChapter: chapter.id, after: chapter.scenes.last?.id) }
        Button("Neues Kapitel danach", systemImage: "folder.badge.plus") { model.addChapter(after: chapter.id) }
        Button("Kapitel nach oben", systemImage: "arrow.up") { model.moveChapter(chapter.id, by: -1) }
            .disabled(index == 0)
        Button("Kapitel nach unten", systemImage: "arrow.down") { model.moveChapter(chapter.id, by: 1) }
            .disabled(index == model.chapters.count - 1)
        Button("Kapitel auflösen (Szenen bleiben)", systemImage: "folder.badge.minus") { model.removeChapter(chapter.id) }
            .disabled(model.chapters.count < 2)
    }
}

/// Plain text editing of one scene's prose; the front matter stays as it is. Written to disk a
/// moment after typing stops (versions are made by "Version sichern" or "Abgleichen").
struct SceneEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let sceneID: String
    @State private var title = ""
    @State private var keyboardShown = false

    var body: some View {
        EditorHost(editor: model.editor, editable: !model.changingFiles)
            .ignoresSafeArea(.container, edges: .bottom)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { model.editor.fit(width: $0, category: UIContentSizeCategory(dynamicTypeSize)) }
            .onChange(of: dynamicTypeSize) { _, size in model.editor.fit(width: model.editor.fittedWidth, category: UIContentSizeCategory(size)) }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                Button("Details …", systemImage: "info.circle") { Task { await model.showDetails(scene: sceneID) } }
                Button("Szene umbenennen …", systemImage: "pencil") { model.startRenamingScene(sceneID) }
                Section("Textgröße") {
                    ControlGroup {
                        Button("Kleiner", systemImage: "textformat.size.smaller") { model.changeTextScale(by: -1) }
                            .disabled(!model.canChangeTextScale(by: -1))
                        Button("Größer", systemImage: "textformat.size.larger") { model.changeTextScale(by: 1) }
                            .disabled(!model.canChangeTextScale(by: 1))
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if keyboardShown { FormatBar(editor: model.editor) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
                model.editor.removeFieldArrows()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardShown = false }
            // Again whenever the book was read anew (a version saved, a sync, a new title).
            .task(id: model.revision) {
                title = model.scene(sceneID)?.displayTitle ?? ""
                await model.openInEditor(sceneID)
            }
            .onDisappear { Task { await model.persistEditor() } }
    }
}
