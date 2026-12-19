import SwiftUI
import ZadurKit

@main
struct ZadurMobileApp: App {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let servers = DefaultsServerTrust()
        ServerTrust.store = servers
        ServerCertificates.store = DefaultsServerCertificates()
        let model = AppModel()
        // Books from before this was recorded: their servers were set up here.
        if !servers.hasRecords { servers.begin(with: model.localBooks.flatMap(\.serverAddresses)) }
        _model = State(initialValue: model)
    }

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
            guard phase != .active else { return model.cameBack() }
            let left = phase == .background
            if left { model.isAway = true }
            let time = BackgroundTime("Szene sichern")
            Task {
                await model.takeSnapshot()  // writes it to disk first
                if left { model.sendByItself() }  // the snapshot too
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

/// The server's address and how to log in there: to get a book from a server, to give the open
/// book one, or to give its server a new address. Over HTTPS with a name and a password or
/// token. Zadur mobile has no SSH, so that its only encryption is Apple's
/// (scripts/build-libgit2-ios.sh).
struct ServerSheet: View {
    @Environment(AppModel.self) private var model
    let task: ServerTask

    /// An SSH address: `ssh://…` or git's short form `git@server:ich/buch.git`.
    static func isSSH(_ address: String) -> Bool {
        let address = address.trimmingCharacters(in: .whitespaces).lowercased()
        return address.hasPrefix("ssh://") || (!address.contains("://") && address.contains("@") && address.contains(":"))
    }

    /// The HTTPS address a server likely has for the book at the SSH `address`: the same server
    /// and path, as Gitea, GitHub and GitLab have them, without SSH's user and port.
    static func httpsAddress(for address: String) -> String {
        let address = address.trimmingCharacters(in: .whitespaces)
        var host = "", path = ""
        if address.lowercased().hasPrefix("ssh://") {
            let components = URLComponents(string: address)
            host = components?.host ?? ""
            path = components?.path ?? ""
        } else if let at = address.firstIndex(of: "@"), let colon = address[at...].firstIndex(of: ":") {
            host = String(address[address.index(after: at)..<colon])
            path = String(address[address.index(after: colon)...])
        }
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        if !path.hasPrefix("/") { path = "/" + path }
        return "https://\(host)\(path)"
    }

    private var title: String {
        switch task {
        case .load: "Vom Server laden"
        case .connect: "Mit Server verbinden"
        case .changeAddress: "Neue Serveradresse"
        }
    }

    private var footer: String {
        switch task {
        case .load:
            "Die Adresse mit https://, die dein Server zum Klonen anzeigt. Ein Buch, das schon auf diesem Gerät ist, wird nur geöffnet."
        case .connect:
            "Lege auf dem Server ein leeres Repository an (in Gitea ohne README) und gib hier seine Adresse an. Das Buch geht mit seiner ganzen Geschichte dorthin; danach gleicht „Abgleichen“ es ab."
        case .changeAddress where Self.isSSH(model.serverAddress ?? ""):
            "Dieses Buch kam über SSH (\(model.serverAddress ?? "")). Gib die Adresse desselben Buchs mit https:// an. Zadur prüft, ob das Buch dort liegt, und gleicht dann ab."
        case .changeAddress:
            "Die neue Adresse desselben Buchs, etwa wenn der Server umgezogen ist. Zadur prüft, ob das Buch dort liegt, und gleicht dann ab."
        }
    }

    private func start() async {
        switch task {
        case .load: await model.loadBook()
        case .connect: await model.connect()
        case .changeAddress: await model.changeServer()
        }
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
                    Text(footer)
                }

                if Self.isSSH(model.address) {
                    Section {
                        Button("https-Adresse nehmen") { model.address = Self.httpsAddress(for: model.address) }
                    } footer: {
                        Text("SSH kann Zadur auf dem \(AppModel.deviceName) nicht. Dein Server zeigt zum Klonen auch eine Adresse mit https:// (Gitea: „HTTPS“ über der Adresse); dort meldest du dich mit Name und Zugriffstoken an.")
                    }
                }

                if let server {
                    LoginFields(footer: server.secure
                        ? LoginFields.tokenHint + " Gilt für alle Bücher auf \(server.name)."
                        : "Ohne https gehen Name und Passwort unverschlüsselt durchs Netz: nur im eigenen Heimnetz.")
                }

                Section {
                    Button {
                        Task { await start() }
                    } label: {
                        switch task {
                        case .load: Label("Laden", systemImage: "arrow.down.circle")
                        case .connect: Label("Verbinden und senden", systemImage: "arrow.up.circle")
                        case .changeAddress: Label("Adresse ändern und abgleichen", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(model.busy || model.address.trimmingCharacters(in: .whitespaces).isEmpty || Self.isSSH(model.address))
                    StatusRow()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { model.serverTask = nil }.disabled(model.busy) }
            }
            .interactiveDismissDisabled(model.busy)
            .onAppear { model.fillLogin() }
            .certificateSheet()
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
                        Task { await model.sync(login: model.typedLogin) }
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
            .certificateSheet()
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
    @State private var showsBookDetails = false
    @State private var showsStats = false
    @State private var showsTimeline = false
    @State private var showsProofs = false
    @State private var showsSpelling = false
    @State private var showsSaveCopy = false
    @State private var showsBackups = false
    @State private var showsExport = false
    @State private var asksForAuthor = false
    @State private var deleting: SceneRow?
    /// The contents beside the text, also upright (`.automatic` would hide them there).
    @State private var columns = NavigationSplitViewVisibility.all
    /// The contents stepped aside for the inbox, and come back when it closes.
    @State private var hidContents = false
    @State private var width: CGFloat = 0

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
            if model.hasServer {
                // Touch and hold for how it stands, and the server's address.
                Menu {
                    Section(model.serverDetail) {
                        Button {
                            model.askForNewAddress()
                        } label: {
                            Label("Serveradresse ändern …", systemImage: "server.rack")
                        }
                    }
                } label: {
                    Label(model.serverTaskNote?.text ?? "Abgleichen", systemImage: model.serverTaskNote?.symbol ?? "arrow.triangle.2.circlepath")
                } primaryAction: {
                    Task { await model.sync() }
                }
                .disabled(model.busy)
            } else {
                Button {
                    Task { await model.sync() }
                } label: {
                    Label("Mit Server verbinden", systemImage: "arrow.up.circle")
                }
                .disabled(model.busy)
            }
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
        @Bindable var find = model.find
        NavigationSplitView(columnVisibility: $columns) {
            Group {
                // Two lists: in one, the selected row would stay marked at its place.
                if find.isActive {
                    List { FindResults() }
                } else {
                    List(selection: $model.selectedSceneID) { contents }
                }
            }
            .searchable(text: $find.query, isPresented: $find.isPresented, prompt: "Im ganzen Buch suchen")
            .onSubmit(of: .search) { Task { await find.submit() } }
            .navigationTitle(model.bookTitle ?? "")
            // Tap the book's title: what's about the whole book, and its versions (the Mac's
            // version menu). Inline, also on iPhone: a large title there opens no menu.
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                Section {
                    // Side by side, and copies and backups together in one line: the menu is only so
                    // high, above all on iPhone, and what's below its edge isn't found.
                    ControlGroup {
                        Button("Statistik", systemImage: "chart.bar") { showsStats = true }
                        Button("Zeitleiste", systemImage: "calendar") { showsTimeline = true }
                        Button("Nachweise", systemImage: "checkmark.seal") { showsProofs = true }
                    }
                    Button("Buch-Details …", systemImage: "book.closed") { showsBookDetails = true }
                    Button("Rechtschreibung", systemImage: "textformat.abc") { showsSpelling = true }
                    Button(model.openFeedbackCount == 0 ? "Feedback" : "Feedback (\(model.openFeedbackCount) offen)", systemImage: "tray") { model.showFeedback() }
                    Button("Exportieren …", systemImage: "square.and.arrow.up") { showsExport = true }
                    Menu("Kopie und Backups", systemImage: "archivebox") {
                        Button("Sichern unter …", systemImage: "plus.square.on.square") { showsSaveCopy = true }
                        Button("Backups …", systemImage: "archivebox") { showsBackups = true }
                    }
                    .menuOrder(.fixed)
                }
                VersionMenuItems()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Bücher") { Task { await model.closeBook() } }
                }
                if isCompact { bookActions }
            }
            .bottomBar {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        // Which version is open, while it's an experiment.
                        if model.isOnExperiment {
                            Menu {
                                VersionMenuItems()
                            } label: {
                                Label(model.branchName, systemImage: "flask")
                                    .font(.footnote.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .accessibilityLabel("Experiment „\(model.branchName)“")
                            .accessibilityHint("Fassung wechseln, Experimente, Meilensteine")
                        }
                        // What syncing by itself left to the writer.
                        if let task = model.serverTaskNote {
                            Button {
                                Task { await model.sync() }
                            } label: {
                                Label(task.text, systemImage: task.symbol)
                                    .font(.footnote.weight(.semibold))
                                    .lineLimit(1)
                            }
                        }
                        Button {
                            showsStats = true
                        } label: {
                            let note = model.hasServer ? model.serverNote : "nur auf diesem \(AppModel.deviceName)"
                            Text((model.totalWords == 1 ? "1 Wort" : "\(model.totalWords) Wörter") + (note.map { " · " + $0 } ?? ""))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Zeigt die Statistik")
                    }
                    .opacity(isCompact && !model.status.isEmpty ? 0 : 1)  // the message is in the same place
                    Spacer()
                    Menu {
                        Button("Neue Szene", systemImage: "doc.badge.plus") { model.addScene(after: model.selectedSceneID) }
                        Button("Neues Kapitel", systemImage: "folder.badge.plus") { model.addChapter(after: model.selectedChapterID) }
                        Menu("Buchseite", systemImage: "doc.plaintext") {
                            ForEach(PageKind.allCases) { kind in
                                Button(kind.label, systemImage: kind.symbol) { model.addPage(kind) }
                            }
                        }
                        .menuOrder(.fixed)  // in the book's order, though the menu opens upwards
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
        // Beside the text, which it's about; on iPhone a sheet that leaves the text in view.
        .inspector(isPresented: $model.showsFeedback) {
            FeedbackInbox()
                .inspectorColumnWidth(min: 300, ideal: 340, max: 420)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .onChange(of: model.showsFeedback) { _, shows in
            // Upright, three columns would leave the text a narrow strip.
            if shows, !isCompact, columns == .all, width < 1100 {
                columns = .detailOnly
                hidContents = true
            } else if !shows, hidContents {
                columns = .all
                hidContents = false
            }
        }
        .background {
            // ⌘F with a keyboard; a short selection becomes the search, as on the Mac.
            Button("Im ganzen Buch suchen") { startFinding() }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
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
            Button(isPage(scene) ? "Seite löschen" : "Szene löschen", role: .destructive) { model.deleteScene(scene.id, openingNext: !isCompact) }
        } message: { scene in
            let what = isPage(scene) ? "Die Seite" : "Die Szene"
            Text(model.isSaved(scene: scene.id)
                 ? "\(what) verschwindet aus dem Buch. Alle gesicherten Versionen bleiben im Verlauf erhalten."
                 : "\(what) ist noch in keiner Version gesichert und ist dann verloren.")
        }
        .alert("Mit diesem Server abgleichen?", isPresented: Binding(get: { model.unknownServer != nil }, set: { if !$0 { model.unknownServer = nil } }),
               presenting: model.unknownServer) { _ in
            Button("Abgleichen") { Task { await model.trustServer() } }
            Button("Abbrechen", role: .cancel) {}
        } message: { address in
            Text("Dieses Buch nennt einen Server, den dieses \(AppModel.deviceName) noch nicht kennt: \(address)\n\nDas ganze Buch geht dorthin. Stimm nur zu, wenn es dein Server ist.")
        }
        .sheet(isPresented: $asksForAuthor) { AuthorSheet() }
        .sheet(item: $model.serverTask) { ServerSheet(task: $0) }
        .sheet(item: $model.loginRequest, onDismiss: { model.leaveToTheLine() }) { LoginSheet(request: $0) }
        .certificateSheet(active: model.serverTask == nil && model.loginRequest == nil)
        .fullScreenCover(isPresented: Binding(get: { model.openMerge != nil }, set: { _ in })) { MergeView() }
        .sheet(isPresented: $showsVersions) { VersionsSheet { showsVersions = false } }
        .sheet(isPresented: $showsBookDetails) { BookDetailsSheet() }
        .sheet(isPresented: $showsStats) { StatsSheet { showsStats = false } }
        .sheet(isPresented: $showsTimeline) { TimelineSheet { showsTimeline = false } }
        .sheet(isPresented: $showsProofs) { ProofSheet() }
        .sheet(isPresented: $showsSpelling) { SpellingSheet() }
        .sheet(isPresented: $showsSaveCopy) { SaveCopySheet() }
        .sheet(isPresented: $showsBackups) { BackupSheet() }
        .sheet(isPresented: $showsExport) { ExportSheet() }
        .sheet(item: $model.versionSheet) { VersionSheetView(sheet: $0) }
        .sheet(isPresented: $model.showsWiki) { WikiSheet() }
        .sheet(isPresented: $model.showsComments, onDismiss: { model.commentsClosed() }) { CommentsSheet() }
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

    private func startFinding() {
        let selected = model.editor.selectionForWiki
        if !selected.isEmpty { model.find.query = selected }
        columns = .all
        model.find.isPresented = true
    }

    /// The table of contents: the book's pages and chapters.
    @ViewBuilder private var contents: some View {
        if !model.contents.front.isEmpty {
            Section("Buchanfang") {
                ForEach(model.contents.front) { pageRow($0) }
            }
        }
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
        if !model.contents.back.isEmpty {
            Section("Buchende") {
                ForEach(model.contents.back) { pageRow($0) }
            }
        }
        if !model.contents.unplaced.isEmpty {
            Section {
                ForEach(model.contents.unplaced) { sceneRow($0, in: nil) }
            } header: {
                Text("Nicht zugeordnet")
            } footer: {
                Text("Szenen, die in keinem Kapitel stehen. Lange drücken: in ein Kapitel verschieben.")
            }
        }
    }

    private func isPage(_ scene: SceneRow) -> Bool { (model.contents.front + model.contents.back).contains { $0.id == scene.id } }

    /// A book page: its symbol instead of the status dot; its kind, place and deletion in the menu.
    private func pageRow(_ page: PageRow) -> some View {
        HStack {
            Image(systemName: page.kind.symbol)
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityLabel(page.kind.label)
            Text(page.scene.title).lineLimit(1)
            Spacer()
            Text("\(page.scene.words)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .tag(page.id)
        .contextMenu {
            Button("Details …", systemImage: "info.circle") { Task { await model.showDetails(scene: page.id) } }
            Button("Seite umbenennen …", systemImage: "pencil") { model.startRenamingScene(page.id) }
            Picker("Art der Seite", systemImage: "doc.plaintext", selection: Binding(get: { page.kind }, set: { model.setPageKind($0, of: page.id) })) {
                ForEach(PageKind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            Button("Nach oben", systemImage: "arrow.up") { model.movePage(page.id, by: -1) }
                .disabled(model.contents.front.first?.id == page.id)
            Button("Nach unten", systemImage: "arrow.down") { model.movePage(page.id, by: 1) }
                .disabled(model.contents.back.last?.id == page.id)
            moveMenu(page.id, from: nil)
            Divider()
            Button("Seite löschen …", systemImage: "trash", role: .destructive) { deleting = page.scene }
        }
        .swipeActions { Button("Löschen") { deleting = page.scene }.tint(.red) }
    }

    private func moveMenu(_ id: String, from chapter: ChapterRow?) -> some View {
        Menu("In Kapitel verschieben", systemImage: "arrow.turn.down.right") {
            ForEach(model.chapters) { target in
                Button(target.title) { model.moveScene(id, toChapter: target.id) }
                    .disabled(target.id == chapter?.id)
            }
        }
    }

    /// `chapter`: nil for a scene no chapter has.
    private func sceneRow(_ scene: SceneRow, in chapter: ChapterRow?) -> some View {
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
            if let chapter {
                Button("Neue Szene danach", systemImage: "doc.badge.plus") { model.addScene(toChapter: chapter.id, after: scene.id) }
            }
            moveMenu(scene.id, from: chapter)
            Menu("Zur Buchseite machen", systemImage: "doc.plaintext") {
                ForEach(PageKind.allCases) { kind in
                    Button(kind.label, systemImage: kind.symbol) { model.makePage(scene.id, kind: kind) }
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
    @Environment(\.horizontalSizeClass) private var sizeClass
    let sceneID: String
    @State private var title = ""
    @State private var keyboardShown = false
    /// Where the place for the text ends: at the keyboard, or at the screen's lower edge.
    @State private var bottom: CGFloat = 0

    /// What the feedback inbox covers of it, on iPhone a sheet over the lower half.
    private var covered: CGFloat {
        guard sizeClass == .compact, model.showsFeedback, let top = model.feedbackTop else { return 0 }
        return max(0, bottom - top)
    }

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
                if keyboardShown, model.editor.hasFocus { FormatBar(editor: model.editor) }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.find.isActive { FindBar() }
            }
            .padding(.bottom, covered)
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).maxY }) { bottom = $0 }
            .background { if covered > 0 { Color.paper.ignoresSafeArea() } }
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

private extension Color {
    /// The editor's background (`--zadur-bg` in editor/src/editor.css).
    static let paper = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0x1c / 255, green: 0x1b / 255, blue: 0x19 / 255, alpha: 1)
            : UIColor(red: 0xfb / 255, green: 0xfa / 255, blue: 0xf7 / 255, alpha: 1)
    })
}

private extension View {
    /// A row below a list that scrolls behind it: with the system's fade where there is one.
    @ViewBuilder func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .bottom, content: bar)
        } else {
            safeAreaInset(edge: .bottom) { bar().background(.bar) }
        }
    }
}
