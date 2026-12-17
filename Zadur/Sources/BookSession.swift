import AppKit
import ZadurCore

/// One open book in the window: structure, the scene in the editor, saving, history and safety.
@MainActor
final class BookSession: ObservableObject {
    let book: Book
    let editor: EditorController

    @Published private(set) var manifest: Manifest
    @Published private(set) var selectedSceneID: String?
    @Published private(set) var currentScene: SceneFile?
    @Published private(set) var titles: [String: String] = [:]
    @Published private(set) var statuses: [String: SceneStatus] = [:]
    @Published private(set) var synopses: [String: String] = [:]
    @Published private(set) var wordCounts: [String: Int] = [:]
    @Published private(set) var unplacedSceneIDs: [String] = []

    /// Editor text not yet written to disk.
    @Published var isWritingPending = false
    /// Changes on disk that aren't in a saved version yet.
    @Published var hasChangesSinceVersion = false
    @Published var lastVersion: Git.Commit?

    @Published var toast: Toast?
    @Published var errorMessage: String? {
        didSet { if let errorMessage { DiagnosticsLog.record(errorMessage) } }
    }
    @Published private(set) var syncFinding: SyncLocation.Finding?
    @Published private(set) var health: HealthCheck.Report?

    // Versions: main version, experiments, milestones (see BookSession+Versions.swift)
    @Published var mainBranch = "main"
    @Published var branch = "main"
    @Published var branchName = "Hauptfassung"
    @Published var experiments: [Experiment] = []
    @Published var milestones: [Milestone] = []
    @Published var sheet: Sheet?
    @Published var adoption: Adoption?
    @Published var isBusy = false
    /// The question before turning the book's quotation marks into its style (BookSession+Quotes.swift).
    @Published var quoteConversion: QuoteConversion?

    // Server (see BookSession+Server.swift)
    @Published var serverURL: String?
    @Published var zadurKey: SSHKey?
    @Published var syncState: SyncState = .off
    /// The book still ends in .stet (from when Zadur was called Stet), and nobody said to leave it.
    @Published var offersNewExtension = false
    /// Git settings taken out of this book because they could start programs (RepositoryGuard).
    @Published var removedSettings: [String] = []
    var syncTask: Task<Void, Never>?
    /// While git changes the files (adopting, switching, merging, pulling), the editor must not
    /// write its (older) text over them.
    var isChangingFiles = false

    // Notes and feedback (see BookSession+Feedback.swift)
    @Published var notes: [NoteItem] = []
    /// The writer's name when it isn't among the book's authors (nil in one's own book).
    @Published var readerName: String?
    /// This Mac marks the book as the writer's own (a pen name): comments carry no name anyway.
    @Published var markedOwnBook = false
    /// The name new comments carry because the book is someone else's; nil in one's own.
    var commentAuthor: String? { markedOwnBook ? nil : readerName }
    @Published var feedback: [FeedbackEntry] = []
    @Published var backupWarning: String?
    @Published var wiki: [WikiEntry] = []
    /// Changes whenever the cover image does (its file name may stay the same).
    @Published var coverRevision = 0
    @Published private(set) var sceneFacts: [String: [Fact]] = [:]
    // Signatures and timestamps
    @Published var stamps: [String: [StampRecord]] = [:]
    @Published var signatures: [String: SignatureInfo] = [:]
    @Published var signerLabels: [String: String] = [:]
    @Published var pendingStampCount = 0
    @Published var isStamping = false
    @Published var stampProblem: String?
    @Published var signingProblem: String? {
        didSet { if let signingProblem { DiagnosticsLog.record("Ohne Signatur gesichert: \(signingProblem)") } }
    }
    @Published var proofMessage: String?
    // Spelling
    var spelling: SpellingChecker?
    var spellCheckTask: Task<Void, Never>?
    /// "Ignorieren": words left alone until the book is closed.
    var ignoredWords: Set<String> = []
    @Published var spellingIssues: [SpellingIssue] = []
    /// Apostrophe hints in the open scene (for the right-click menu).
    var currentHints: [SpellingHint] = []
    @Published var isReviewingSpelling = false
    @Published var spellingReviewed: Date?
    @Published var wikiNotice: String?
    @Published var stats: WritingStats?

    @Published private(set) var history: [Book.SceneVersion] = []
    @Published private(set) var isLoadingHistory = false
    @Published var comparison: Comparison?

    struct Toast: Equatable {
        var message: String
        var commit: String?
        var id = UUID()
    }

    struct Comparison: Equatable {
        let version: Book.SceneVersion
        let oldText: String
        let segments: [WordDiff.Segment]
        let summary: WordDiff.Summary
    }

    /// Find and replace in the whole book (⌘F).
    private(set) lazy var find = FindController(session: self)

    private var autosaveTask: Task<Void, Never>?
    private var persistChain: Task<Void, Never>?
    private var snapshotTimer: Timer?
    private var activeMinutes = Set<Int>()
    private var observers: [NSObjectProtocol] = []

    private static let autosaveDelay: Duration = .milliseconds(1500)
    private static let snapshotInterval: TimeInterval = 10 * 60

    init(book: Book, editor: EditorController) {
        self.book = book
        self.editor = editor
        self.manifest = book.manifest
    }

    // MARK: - Lifecycle

    func start() async {
        // A Crea book from another program may come without history: it starts here.
        let startedHistory = (try? await book.startHistoryIfNeeded()) ?? false
        await book.adoptCreaNames()
        reloadSceneInfo()
        if startedHistory {
            showToast(Toast(message: "Dieses Buch hatte noch keinen Verlauf. Zadur hat ihn mit diesem Stand begonnen."))
        }
        editor.onChange = { [weak self] in self?.editorChanged() }
        editor.onActivity = { [weak self] in self?.activeMinutes.insert(Int(Date().timeIntervalSince1970 / 60)) }
        editor.onOpenWiki = { id in AppModel.shared.openWiki(id) }
        editor.onEscape = { [weak self] in
            guard let find = self?.find, find.isVisible else { return }
            Task { await find.hide() }
        }
        editor.contextMenuProvider = { [weak self] text, range, wikiID in self?.menuItems(text: text, range: range, wikiID: wikiID) ?? [] }
        spelling = SpellingChecker(language: manifest.language)
        loadWiki()
        editor.settings.language = manifest.language

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.persistAndSnapshot() }
        })
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: Self.snapshotInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.persistAndSnapshot() }
        }

        await editor.waitUntilReady()
        await editor.applySettings()
        await pushWikiTerms()
        await pushCommentAuthor()
        let localState = LocalState.load(for: book)
        let first = localState.lastSceneID.flatMap { textOrder.contains($0) ? $0 : nil } ?? manifest.sceneIDs.first ?? textOrder.first
        if let first { await select(first) }

        syncFinding = localState.keepInSyncedFolder ? nil : SyncLocation.detect(book.url)
        lastVersion = try? await book.git.log(limit: 1).first
        hasChangesSinceVersion = !((try? await book.git.changedPaths()) ?? []).isEmpty
        let report = await HealthCheck.run(book)
        health = report.isHealthy ? nil : report
        await refreshVersions()
        await resumeAdoptionIfNeeded()
        offersNewExtension = book.url.pathExtension == Book.legacyFileExtension && LocalState.load(for: book).keepOldExtension != true
        await loadServer()
        if isConnected && adoption == nil { await syncNow() }
        await maybeAutoBackup()
        await startProofs()
        await loadStats()
    }

    /// Writes everything to disk and takes a snapshot. Called before closing or quitting.
    func close() async {
        await persistAndSnapshot()
        snapshotTimer?.invalidate()
        syncTask?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        editor.onChange = nil
        editor.onActivity = nil
        editor.onOpenWiki = nil
        editor.onEscape = nil
        editor.contextMenuProvider = nil
        spellCheckTask?.cancel()
        spelling?.close()
        await editor.setWikiTerms([])
        await editor.setCommentAuthor(nil)
    }

    // MARK: - Scene info for the navigator

    func reloadSceneInfo() {
        let authorsBefore = manifest.authors
        manifest = book.manifest
        if manifest.authors != authorsBefore { Task { await pushCommentAuthor() } }
        if editor.settings.quotes != manifest.quoteStyle { editor.settings.quotes = manifest.quoteStyle }
        unplacedSceneIDs = book.unplacedSceneIDs()
        for id in textOrder {
            guard let scene = try? book.readScene(id) else {
                titles[id] = "Fehlende Datei"
                continue
            }
            cache(scene)
        }
    }

    /// Every scene file of the book in the order of the book: the book pages in front, the story,
    /// the pages at the back, the unplaced scenes. For search, spelling and quotation marks.
    var textOrder: [String] {
        manifest.front.map(\.sceneID) + manifest.sceneIDs + manifest.back.map(\.sceneID) + unplacedSceneIDs
    }

    /// Scene files were changed directly (not through the editor), e.g. by "Alle ersetzen".
    func sceneFilesChanged() {
        reloadSceneInfo()
        hasChangesSinceVersion = true
    }

    private func cache(_ scene: SceneFile) {
        titles[scene.id] = scene.displayTitle
        statuses[scene.id] = scene.status
        synopses[scene.id] = scene.synopsis
        sceneFacts[scene.id] = scene.factList
        wordCounts[scene.id] = TextStats.words(in: scene.body)
    }

    /// Minutes with keystrokes since the last version (not yet in the history).
    var unsavedMinutes: Int { activeMinutes.count }

    var totalWords: Int {
        manifest.sceneIDs.reduce(0) { sum, id in
            sum + (id == selectedSceneID ? editor.words : (wordCounts[id] ?? 0))
        }
    }

    // MARK: - Selecting and editing scenes

    func select(_ id: String?, force: Bool = false) async {
        guard let id, force || id != selectedSceneID else { return }
        if !force { await persist() }
        do {
            let scene = try book.readScene(id)
            comparison = nil
            selectedSceneID = id
            currentScene = scene
            try await editor.load(scene.body)
            editor.focus()
            scheduleSpellCheck(after: .zero)
            await find.sceneChanged()
            var state = LocalState.load(for: book)
            state.lastSceneID = id
            state.save(for: book)
            await loadHistory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func editorChanged() {
        isWritingPending = true
        hasChangesSinceVersion = true
        scheduleSpellCheck()
        find.textChanged()
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            await self?.persist()
        }
    }

    /// Writes the editor's text (and metadata) of the current scene to disk, in order.
    func persist() async {
        // This writes now; a pending autosave would only write again later, possibly in the
        // middle of an adoption or switch.
        autosaveTask?.cancel()
        let previous = persistChain
        let task = Task { [weak self] in
            await previous?.value
            await self?.writeCurrentScene()
        }
        persistChain = task
        await task.value
    }

    private func writeCurrentScene() async {
        // During an adoption the files hold merge results, and while git changes files they are
        // newer than the editor's text: the editor must not overwrite them.
        guard adoption == nil, !isChangingFiles, var scene = currentScene else { return }
        if isWritingPending {
            guard let text = try? await editor.text() else { return }
            scene.body = text
            isWritingPending = false
        }
        do {
            if try book.writeScene(scene) { hasChangesSinceVersion = true }
            currentScene = scene
            cache(scene)
        } catch {
            errorMessage = "Die Szene konnte nicht gesichert werden: \(error.localizedDescription)"
        }
    }

    func updateCurrentScene(_ change: (inout SceneFile) -> Void) {
        guard var scene = currentScene else { return }
        change(&scene)
        currentScene = scene
        Task { await persist() }
    }

    func setStatus(_ status: SceneStatus?, ofScene id: String) {
        if id == selectedSceneID {
            updateCurrentScene { $0.status = status }
            return
        }
        guard var scene = try? book.readScene(id) else { return }
        scene.status = status
        try? book.writeScene(scene)
        cache(scene)
        hasChangesSinceVersion = true
    }

    // MARK: - Structure

    func changeStructure(_ change: () throws -> Void) {
        do {
            try change()
            reloadSceneInfo()
            hasChangesSinceVersion = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addScene(after sceneID: String?) {
        let chapterID = sceneID.flatMap { manifest.chapter(containing: $0)?.id } ?? manifest.chapters.last?.id
        guard let chapterID else { return }
        var newID: String?
        changeStructure { newID = try book.addScene(toChapter: chapterID, after: sceneID).id }
        if let newID { Task { await select(newID) } }
    }

    func addChapter(after chapterID: String?) {
        var newScene: String?
        changeStructure {
            let chapter = try book.addChapter(title: manifest.newChapterTitle, after: chapterID)
            newScene = chapter.sceneIDs.first
        }
        if let newScene { Task { await select(newScene) } }
    }

    func renameChapter(_ chapterID: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        changeStructure { try book.updateManifest { $0.updateChapter(chapterID) { $0.title = trimmed } } }
    }

    func moveScenes(inChapter chapterID: String, from offsets: IndexSet, to destination: Int) {
        changeStructure {
            try book.updateManifest { manifest in
                manifest.updateChapter(chapterID) { $0.sceneIDs.move(fromOffsets: offsets, toOffset: destination) }
            }
        }
    }

    func moveScene(_ sceneID: String, toChapter chapterID: String) {
        changeStructure { try book.updateManifest { $0.moveScene(sceneID, toChapter: chapterID, at: .max) } }
    }

    func moveChapter(_ chapterID: String, by offset: Int) {
        changeStructure { try book.updateManifest { $0.moveStructureNode(containingChapter: chapterID, by: offset) } }
    }

    func removeChapter(_ chapterID: String) {
        changeStructure { try book.updateManifest { $0.removeChapter(chapterID) } }
    }

    func deleteScene(_ id: String) async {
        if id == selectedSceneID {
            await persist()
            let order = textOrder
            let next = order.firstIndex(of: id).flatMap { i in order.indices.contains(i + 1) ? order[i + 1] : (i > 0 ? order[i - 1] : nil) }
            selectedSceneID = nil
            currentScene = nil
            changeStructure { try book.deleteScene(id) }
            if let next { await select(next) } else { try? await editor.load("") }
        } else {
            changeStructure { try book.deleteScene(id) }
        }
    }

    // MARK: - Book pages

    func addPage(_ kind: PageKind) {
        var newID: String?
        changeStructure { newID = try book.addPage(kind).id }
        if let newID { Task { await select(newID) } }
    }

    /// Makes a scene of the story (or an unplaced one) a book page.
    func makePage(_ sceneID: String, kind: PageKind) {
        changeStructure { try book.updateManifest { $0.insertPage(BookPage(kind, sceneID: sceneID)) } }
    }

    func movePage(_ sceneID: String, by offset: Int) {
        changeStructure { try book.updateManifest { $0.movePage(sceneID, by: offset) } }
    }

    func setPageKind(_ kind: PageKind, of sceneID: String) {
        changeStructure { try book.updateManifest { $0.setPageKind(kind, of: sceneID) } }
    }

    func updateBook(_ change: (inout Manifest) -> Void) {
        changeStructure { try book.updateManifest(change) }
    }

    // MARK: - Versions

    func saveVersion() async {
        await persist()
        do {
            guard let result = try await book.saveVersion(activeMinutes: activeMinutes.count) else {
                showToast(Toast(message: "Keine Änderungen seit der letzten Version"))
                return
            }
            activeMinutes.removeAll()
            hasChangesSinceVersion = false
            lastVersion = try? await book.git.log(limit: 1).first
            scheduleSync()
            Task { await maybeAutoBackup() }
            Task { await versionSaved() }
            Task { await loadStats() }
            let delta = result.wordsDelta == 0 ? "" : " · \(result.wordsDelta > 0 ? "+" : "")\(result.wordsDelta.formatted()) Wörter"
            showToast(Toast(message: "Version gesichert" + delta, commit: result.commit))
            await loadHistory()
        } catch {
            errorMessage = "Die Version konnte nicht gesichert werden: \(error.localizedDescription)"
        }
    }

    func addNote(_ text: String, to commit: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await book.git.addNote(trimmed, to: commit)
            showToast(Toast(message: "Notiz gespeichert"))
            await loadHistory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func showToast(_ toast: Toast) {
        self.toast = toast
        let shown = toast
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(shown.commit == nil ? 2.5 : 6))
            if self?.toast == shown { self?.toast = nil }
        }
    }

    /// Keeps the toast up (e.g. while a note is being typed).
    func pinToast() {
        toast?.id = UUID()
    }

    func persistAndSnapshot() async {
        guard adoption == nil else { return }
        await persist()
        _ = try? await book.snapshot(device: DeviceID.current)
    }

    // MARK: - History

    func loadHistory() async {
        guard let id = selectedSceneID else { history = []; return }
        isLoadingHistory = true
        history = (try? await book.history(ofScene: id, device: DeviceID.current)) ?? []
        isLoadingHistory = false
        await loadSignatures(for: history.filter { !$0.isSnapshot }.map(\.commit.hash))
    }

    func compare(with version: Book.SceneVersion) async {
        await persist()
        guard let oldText = await book.text(of: version), let current = currentScene?.body else { return }
        let segments = WordDiff.diff(old: oldText, new: current)
        comparison = Comparison(version: version, oldText: oldText, segments: segments, summary: WordDiff.summary(of: segments))
    }

    /// Puts an older version's text into the editor as one undoable edit.
    func restore(_ comparison: Comparison) async {
        do {
            try await editor.replaceText(comparison.oldText)
            self.comparison = nil
            await persist()
            showToast(Toast(message: "Fassung wiederhergestellt – ⌘Z macht es rückgängig"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Safety

    func keepInSyncedFolder() {
        var state = LocalState.load(for: book)
        state.keepInSyncedFolder = true
        state.save(for: book)
        syncFinding = nil
    }

    /// The writer wants this book to keep ending in .stet.
    func keepOldExtension() {
        var state = LocalState.load(for: book)
        state.keepOldExtension = true
        state.save(for: book)
        offersNewExtension = false
    }

    func dismissHealthWarning() {
        health = nil
    }
}

/// Per-device state stored in the book's git-ignored `.local/` folder.
struct LocalState: Codable {
    var lastSceneID: String?
    var keepInSyncedFolder = false
    var keepOldExtension: Bool?
    // Optional, so state files written before these existed still decode.
    var autoBackup: Bool?
    var backupFolder: String?
    var backupKeep: Int?
    var lastAutoBackup: Date?

    private static func url(for book: Book, name: String = "zadur-state.json") -> URL {
        book.url.appendingPathComponent(Book.localFolder).appendingPathComponent(name)
    }

    static func load(for book: Book) -> LocalState {
        // Stet 1.0 called it state.json; the next save writes the new name.
        for file in [url(for: book), url(for: book, name: "state.json")] {
            if let data = try? Data(contentsOf: file), let state = try? JSONDecoder().decode(LocalState.self, from: data) { return state }
        }
        return LocalState()
    }

    func save(for book: Book) {
        let url = Self.url(for: book)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: url, options: .atomic) }
        try? FileManager.default.removeItem(at: Self.url(for: book, name: "state.json"))
    }
}

/// A short random ID for this Mac, used to name its snapshot ref.
enum DeviceID {
    static var current: String {
        if let id = UserDefaults.standard.string(forKey: "StetDeviceID") { return id }
        let id = ZadurID.make()
        UserDefaults.standard.set(id, forKey: "StetDeviceID")
        return id
    }
}
