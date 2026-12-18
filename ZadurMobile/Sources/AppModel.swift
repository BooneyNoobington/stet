import Foundation
import Observation
import Security
import SwiftUI
import UIKit
import ZadurKit

struct SceneRow: Identifiable, Hashable {
    let id: String
    let title: String
    var words: Int
    var status: SceneStatus? = nil
}

/// A page of the book outside the story (dedication, motto, afterword …).
struct PageRow: Identifiable, Hashable {
    var scene: SceneRow
    let kind: PageKind
    var id: String { scene.id }
}

/// What the contents list shows, in the book's order.
struct Contents {
    var front: [PageRow] = []
    var chapters: [ChapterRow] = []
    var back: [PageRow] = []
    /// Scene files the book doesn't mention ("Nicht zugeordnet", as on the Mac).
    var unplaced: [SceneRow] = []

    /// The story's words; book pages don't count.
    var totalWords: Int { chapters.reduce(0) { $0 + $1.scenes.reduce(0) { $0 + $1.words } } }

    var rows: [SceneRow] { front.map(\.scene) + chapters.flatMap(\.scenes) + back.map(\.scene) + unplaced }

    func title(of id: String) -> String { rows.first { $0.id == id }?.title ?? id }

    /// The scene's words as counted while typing.
    mutating func setWords(_ words: Int, of id: String) {
        for i in front.indices where front[i].id == id { front[i].scene.words = words }
        for c in chapters.indices {
            for i in chapters[c].scenes.indices where chapters[c].scenes[i].id == id { chapters[c].scenes[i].words = words }
        }
        for i in back.indices where back[i].id == id { back[i].scene.words = words }
        for i in unplaced.indices where unplaced[i].id == id { unplaced[i].words = words }
    }
}

/// A book in the library.
struct LocalBook: Identifiable, Hashable {
    let url: URL
    /// Where it's synced; none while the book is only on this device.
    let serverAddresses: [String]
    var hasServer: Bool { !serverAddresses.isEmpty }
    /// From the manifest; the folder's name if that can't be read.
    var title: String
    var authors: [String] = []
    var coverURL: URL?
    /// The cover file's date, so the shelf notices a new cover with the same name.
    var coverDate: Date?
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }

    /// Reads what the shelf shows from the book's manifest.
    init(url: URL) {
        self.url = url
        serverAddresses = (try? GitRepository.open(url))?.serverAddresses ?? []
        let manifest = (try? Data(contentsOf: url.appendingPathComponent(Manifest.fileName)))
            .flatMap { try? Manifest.parse(String(decoding: $0, as: UTF8.self)) }
        let name = url.deletingPathExtension().lastPathComponent
        title = manifest.map(\.title).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? name
        authors = manifest?.authors.filter { !$0.isEmpty } ?? []
        coverURL = manifest.flatMap { CoverFile.url(in: url, manifest: $0) }
        coverDate = coverURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
    }
}

/// What the server sheet is for.
/// A sync that needs a login first.
struct LoginRequest: Identifiable {
    let address: String
    let problem: LoginError.Problem
    var server: String { ServerLogins.server(of: address)?.name ?? address }
    var id: String { address }
}

enum ServerTask: Identifiable {
    /// Get a book from a server.
    case load
    /// Give the open book a server.
    case connect
    /// Give the open book's server a new address.
    case changeAddress
    var id: Self { self }
}

struct ChapterRow: Identifiable {
    let id: String
    let title: String
    /// The part's title on its first chapter.
    let partTitle: String?
    var scenes: [SceneRow]
}

/// The app's state. Git work runs one operation at a time on a background queue.
@MainActor @Observable
final class AppModel {
    var address: String {
        didSet {
            UserDefaults.standard.set(address, forKey: "address")
            fillLogin()
        }
    }
    /// The server sheet's login, for an HTTPS address: filled from the keychain when this device
    /// has one for that server, and kept there once the server took it.
    var loginName = ""
    var loginPassword = ""
    @ObservationIgnored private var loginFilledFor: ServerLogins.Server?
    /// The server refused to sync without a (new) login: the login sheet, while it is open.
    var loginRequest: LoginRequest?
    /// The server's certificate isn't one this device trusts: the sheet that shows it and asks.
    var untrustedCertificate: UntrustedCertificate?
    /// The writer has just agreed to it: go on as soon as the sheet is gone.
    @ObservationIgnored private var agreedToCertificate = false
    /// Who writes on this device; in every version made here.
    var authorName: String {
        didSet {
            UserDefaults.standard.set(authorName, forKey: "authorName")
            pushCommentAuthor()
        }
    }
    var authorEmail: String { didSet { UserDefaults.standard.set(authorEmail, forKey: "authorEmail") } }
    var author: Author? { Author(name: authorName, email: authorEmail) }
    /// The writer was asked who they are in this run of the app (and may have said "later").
    var askedForAuthor = false

    /// A book the writer wants to delete from this device, and what would be lost with it.
    struct Deletion: Identifiable {
        let url: URL
        let warning: String
        var id: URL { url }
    }
    var deletion: Deletion?
    /// The server sheet, while it is open.
    var serverTask: ServerTask?

    /// A scene or chapter whose title the writer is changing.
    struct Renaming {
        enum Kind { case scene, chapter }
        let kind: Kind
        let id: String
        var title: String
    }
    var renaming: Renaming?

    /// Find and replace in the whole book.
    let find = BookFind()

    /// How backups are made, for every book on this device.
    var backupSettings = BackupSettings.stored { didSet { backupSettings.store() } }
    /// The open book's backups, newest first (`listBackups`).
    var backups: [Backup.Info] = []
    var isBackingUp = false
    var backupProblem: String?

    /// "Anführungszeichen angleichen", asked before it changes the book's texts.
    var quoteConversion: QuoteConversion?

    /// Whose details the details sheet shows: a scene's (with its chapter and part) or a chapter's.
    struct DetailsTarget: Identifiable {
        let sceneID: String?
        /// Nil for a book page.
        let chapterID: String?
        var id: String { sceneID ?? chapterID ?? "" }
    }
    var details: DetailsTarget?
    /// A wiki entry to open once the details sheet has gone.
    @ObservationIgnored var wikiAfterDetails: String?

    /// A merge that needs the writer (the server's version, or an experiment being adopted), and
    /// what they decided so far.
    struct OpenMerge {
        let merge: BookMerge
        var decisions: MergeDecisions

        /// Places still to decide.
        var openCount: Int {
            merge.conflicts.reduce(0) { count, conflict in
                guard case .text(let segments) = conflict.kind else { return count + (decisions.isResolved(conflict) ? 0 : 1) }
                return count + segments.indices.filter {
                    if case .conflict = segments[$0] { decisions.passages[conflict.path]?[$0] == nil } else { false }
                }.count
            }
        }
    }
    var openMerge: OpenMerge?

    // Experiments and milestones (AppModel+Versions.swift), as the Mac's toolbar menu has them.
    var mainBranch = "main"
    /// The open version's branch.
    var branch = "main"
    /// "Hauptfassung", or the open experiment's name.
    var branchName = BookVersions.mainVersionName
    var experiments: [Experiment] = []
    var milestones: [Milestone] = []
    var versionSheet: VersionSheet?

    // Signatures and timestamps (AppModel+Proofs.swift).
    let proofs = ProofSettings()
    /// What's known of the signatures on the versions shown, by commit.
    var signatures: [String: SignatureInfo] = [:]
    var stamps: [String: [StampRecord]] = [:]
    /// The names of the keys this book knows, by fingerprint.
    var signerLabels: [String: String] = [:]
    var pendingStamps = 0
    var isStamping = false
    /// Why the last stamps didn't come.
    var stampProblem: String?
    /// Why the last version wasn't signed although it should have been.
    @ObservationIgnored var signingProblem: String?

    private(set) var bookTitle: String?
    /// How the open book stands to its server (QuietSync.swift).
    var serverState = ServerState.unknown
    /// Sync when a book opens and closes, after saving, and when the app is left.
    var syncsByItself = UserDefaults.standard.object(forKey: "syncsByItself") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(syncsByItself, forKey: "syncsByItself")
            if syncsByItself { syncByItself() }
        }
    }
    /// The server of a book this device hasn't synced yet, asked about before the first time.
    var unknownServer: String?
    @ObservationIgnored private(set) lazy var quiet = QuietSync { [weak self] request, cancellation in await self?.syncQuietly(request, cancellation) }
    @ObservationIgnored private(set) lazy var network = NetworkWatch { [weak self] in self?.networkChanged() }
    @ObservationIgnored private var isBringingIn = false
    /// The app is in the background.
    @ObservationIgnored var isAway = false
    /// False while the open book is only on this device.
    private(set) var hasServer = false
    /// The open book's server, if it has one.
    private(set) var serverAddress: String?
    private(set) var contents = Contents()
    var chapters: [ChapterRow] { contents.chapters }
    var totalWords: Int { contents.totalWords }
    private(set) var versions: [GitCommit] = []
    /// The open book's writing statistics, read when they're shown.
    private(set) var stats: WritingStats?
    /// The minutes with typing since the last version (`Crea-Active-Minutes`), as on the Mac.
    var activeMinutes = Set<Int>()
    var status = ""
    private(set) var busy = false
    /// Git may change the scenes' files (syncing, merging, loading): nothing is typed meanwhile.
    private(set) var changingFiles = false
    /// Timings and events, newest first.
    private(set) var log: [String] = []
    private(set) var localBooks: [LocalBook] = []
    var selectedSceneID: String?
    /// Goes up whenever the book is read again (after saving or syncing), so editors reload.
    private(set) var revision = 0

    /// `status` tells of something that went wrong.
    @ObservationIgnored var isProblem = false
    @ObservationIgnored private(set) var book: MobileBook?
    /// The writing pane (the Mac's editor), made when the first scene opens.
    @ObservationIgnored private var madeEditor: WebEditor?
    /// The scene in the editor, and its text as last loaded or written to disk.
    @ObservationIgnored private(set) var editorSceneID: String?
    @ObservationIgnored private var editorBody: String?
    /// Typed since the editor's text was last written to disk.
    @ObservationIgnored private var editorDirty = false
    @ObservationIgnored private var pendingWrite: Task<Void, Never>?
    /// Takes a snapshot every ten minutes while a book is open, as the Mac does.
    @ObservationIgnored private var snapshotTimer: Task<Void, Never>?
    private static let snapshotInterval: Duration = .seconds(10 * 60)
    /// The open scene's versions and snapshots, while the Verlauf shows them.
    private(set) var sceneHistory: SceneHistory?
    /// The book's wiki, by kind and title (notes are entries of the kind "Notiz").
    private(set) var wiki: [WikiEntry] = []
    var showsWiki = false
    /// The wiki's open entries (a NavigationStack path of entry IDs).
    var wikiPath: [String] = []
    /// A passage to show once its scene is open: a wiki name's first mention ("Kommt vor in"),
    /// or a comment from the list.
    @ObservationIgnored private var pendingPassage: (sceneID: String, range: NSRange)?
    /// The book's comments and TODOs, in reading order, while the list shows them.
    private(set) var notes: [NoteItem] = []
    var showsComments = false
    /// What readers sent back (AppModel+Feedback.swift).
    var feedback: [FeedbackEntry] = []
    var showsFeedback = false
    /// On iPhone: where the inbox's sheet begins, half up (from the window's top); the text ends there.
    var feedbackTop: CGFloat?
    /// The inbox's open entry (a NavigationStack path of entry IDs).
    var feedbackPath: [String] = []
    /// The inbox opens once the comments' sheet has gone.
    @ObservationIgnored var feedbackAfterComments = false
    @ObservationIgnored private var wikiTermsTask: Task<Void, Never>?
    /// The spelling check of the open book (iOS's dictionaries, the Mac's rules).
    @ObservationIgnored private(set) var spelling: SpellChecker?
    /// Every unknown word of the book, while its list is open.
    var spellingReview = SpellingReview()
    var spellingReviewState = SpellingReviewState.checking(0)
    @ObservationIgnored private var spellCheckTask: Task<Void, Never>?
    /// "Ignorieren": until the book is closed.
    @ObservationIgnored private(set) var ignoredWords: Set<String> = []
    @ObservationIgnored private var currentHints: [SpellingHint] = []
    /// Checks put off while iOS loads its dictionaries (see `SpellChecker.isReady`).
    @ObservationIgnored private var spellingRetries = 0
    /// Marks unknown words in the text (on by default, as on the Mac).
    var checkSpelling = UserDefaults.standard.object(forKey: "checkSpelling") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(checkSpelling, forKey: "checkSpelling")
            scheduleSpellCheck(after: .zero)
        }
    }
    /// The writer's own factor on iOS's text size, for the book's text (`WebEditor.textScale`):
    /// tenths from 80 % to 200 %, 1 being as iOS has it.
    var textScale = AppModel.storedTextScale {
        didSet {
            UserDefaults.standard.set(textScale, forKey: "textScale")
            madeEditor?.textScale = textScale
        }
    }
    static let textScales: ClosedRange<Double> = 0.8...2.0
    private static var storedTextScale: Double {
        guard let stored = UserDefaults.standard.object(forKey: "textScale") as? Double else { return 1 }
        return min(max(stored, textScales.lowerBound), textScales.upperBound)
    }

    private func textScale(movedBy steps: Int) -> Double { ((textScale * 10).rounded() + Double(steps)) / 10 }
    func canChangeTextScale(by steps: Int) -> Bool { Self.textScales.contains(textScale(movedBy: steps)) }
    func changeTextScale(by steps: Int) {
        guard canChangeTextScale(by: steps) else { return }
        textScale = textScale(movedBy: steps)
    }

    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private static var queue: DispatchQueue { LibGit2Engine.queue }

    init() {
        address = UserDefaults.standard.string(forKey: "address") ?? ""
        authorName = UserDefaults.standard.string(forKey: "authorName") ?? ""
        authorEmail = UserDefaults.standard.string(forKey: "authorEmail") ?? ""
        try? FileManager.default.createDirectory(at: Self.booksFolder, withIntermediateDirectories: true)
        Self.removeSSHLeftovers()
        Self.removeUnfinishedCopies()
        refreshLocalBooks()
        find.model = self
        DeviceSigning.onFailure = { [weak self] reason in Task { @MainActor in self?.signingProblem = reason } }
    }

    /// Zadur mobile once synced over SSH, with a key made on the device; it no longer does
    /// (scripts/build-libgit2-ios.sh). The key goes, so no key a server may still let in stays
    /// unused on the device, and so do its public half in Files and the servers' host keys.
    private static func removeSSHLeftovers() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.booneynoobington.zadur.mobile.ssh"] as CFDictionary)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for leftover in [documents.appendingPathComponent("zadur-mobile.pub"), support.appendingPathComponent("known_hosts.json")] {
            try? FileManager.default.removeItem(at: leftover)
        }
    }

    /// What's left if the app ended in the middle of "Sichern unter" (`BookCopy.staging`).
    private static func removeUnfinishedCopies() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: booksFolder.path)) ?? []
        where name.hasPrefix(".") && name.contains(".crea.zadur-") {
            try? FileManager.default.removeItem(at: booksFolder.appendingPathComponent(name))
        }
    }

    // MARK: Places

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    /// The books' working copies: in the app's own container ("On My iPad › Zadur" in Files),
    /// not in iCloud Drive (see docs/mobile-spike.md).
    static var booksFolder: URL { documents.appendingPathComponent("Books", isDirectory: true) }

    static func bookName(for address: String) -> String {
        var name = address.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? "Buch"
        if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
        if !name.hasSuffix(".crea") { name += ".crea" }
        return name
    }

    /// `buch.crea`, or `buch 2.crea` if there is one already: a book on this device is never replaced.
    nonisolated static func freeLocation(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        var url = folder.appendingPathComponent(base + ".crea")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(number).crea")
            number += 1
        }
        return url
    }

    func refreshLocalBooks() {
        localBooks = ((try? FileManager.default.contentsOfDirectory(at: Self.booksFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "crea" }
            .map { LocalBook(url: $0) }
            .sorted {
                // By title; two books may have the same one, then by folder.
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : order == .orderedAscending
            }
    }

    // MARK: Covers

    /// Makes `image` (a file from Photos or Files) the cover of `book`, which isn't open, as the
    /// Mac does: `assets/cover.jpg` or `.png`, other formats as JPEG. Saved with the book's next
    /// version, like any change.
    func setCover(of book: LocalBook, from image: URL) async {
        await perform("Titelbild") {
            try await background {
                let manifest = try Self.manifest(of: book.url)
                let path = try CoverFile.write(image, into: book.url, replacing: CoverFile.url(in: book.url, manifest: manifest))
                try Self.updateManifest(of: book.url) { $0.cover = path }
            }
            refreshLocalBooks()
        }
    }

    func removeCover(of book: LocalBook) async {
        await perform("Titelbild") {
            try await background {
                if let old = CoverFile.url(in: book.url, manifest: try Self.manifest(of: book.url)) {
                    try FileManager.default.removeItem(at: old)
                }
                try Self.updateManifest(of: book.url) { $0.cover = nil }
            }
            refreshLocalBooks()
        }
    }

    nonisolated private static func manifest(of book: URL) throws -> Manifest {
        try Manifest.parse(String(decoding: try Data(contentsOf: book.appendingPathComponent(Manifest.fileName)), as: UTF8.self))
    }

    /// As `MobileBook.updateManifest`, for a book that isn't open.
    nonisolated private static func updateManifest(of book: URL, _ change: (inout Manifest) -> Void) throws {
        var manifest = try manifest(of: book)
        change(&manifest)
        try Data(manifest.yaml().utf8).write(to: book.appendingPathComponent(Manifest.fileName), options: .atomic)
    }

    /// The folder name for a book titled `title` (no slashes, no hidden files).
    nonisolated static func folderName(for title: String) -> String {
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return name.isEmpty ? "Neues Buch" : name
    }

    /// "iPhone" or "iPad", for "only on this iPhone".
    static var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    /// How to log in at `address`: with `login`, or the one kept for that server.
    func credentials(for address: String, login: ServerLogin? = nil) -> GitCredentials {
        let login = login ?? ServerLogins.login(for: address)
        return GitCredentials(userName: login?.name, password: login?.password)
    }

    /// The login typed in the server sheet, for an HTTPS address.
    private var sheetLogin: ServerLogin? {
        guard ServerLogins.server(of: address) != nil, !loginPassword.isEmpty else { return nil }
        return typedLogin
    }

    /// Fills the sheet's login from the keychain when the address names a server this device
    /// has one for, and empties what was filled for another server.
    func fillLogin() {
        let server = ServerLogins.server(of: address)
        guard server != loginFilledFor else { return }
        if loginFilledFor != nil { loginName = ""; loginPassword = "" }
        loginFilledFor = nil
        if let server, let login = ServerLogins.login(for: address) {
            loginName = login.name
            loginPassword = login.password
            loginFilledFor = server
        }
    }

    /// Keeps a login the server has just taken.
    private func keep(_ login: ServerLogin?, for address: String) {
        guard let login else { return }
        do {
            try ServerLogins.save(login, for: address)
            loginFilledFor = ServerLogins.server(of: address)
        } catch {
            record("Anmeldung nicht gespeichert: \(error.localizedDescription)")
        }
    }

    // MARK: Background work

    func background<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    func record(_ line: String) {
        log.insert(line, at: 0)
        print("ZADUR-SPIKE \(line)")
    }

    func timed<T>(_ label: String, _ work: @escaping () throws -> T) async throws -> T {
        let (value, seconds) = try await background { () throws -> (T, TimeInterval) in
            let start = Date()
            let value = try work()
            return (value, Date().timeIntervalSince(start))
        }
        record(String(format: "%@: %.3f s", label, seconds))
        return value
    }

    /// `keepsText`: the scenes' files stay as they are (saving a version, sending), so the
    /// writer can go on typing.
    func perform(_ label: String, keepsText: Bool = false, _ action: () async throws -> Void) async {
        await broughtIn()
        guard !busy else { return }
        busy = true
        changingFiles = !keepsText
        status = label + " …"
        isProblem = false
        // Leaving the app doesn't cut off a download or a push: iOS gives it a little more time.
        let time = BackgroundTime(label)
        defer {
            busy = false
            changingFiles = false
            time.end()
            fadeStatus()
        }
        do {
            try await action()
            if status == label + " …" { status = "" }
        } catch {
            status = error.localizedDescription
            isProblem = true
            untrustedCertificate = error as? UntrustedCertificate
            record("\(label) fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    /// Runs `work`, which brings in the server's versions by itself, while nothing else works on
    /// the book, with the scenes' files locked if they change. As `perform`, but without a word,
    /// and nil if something else is going on. What the writer starts meanwhile waits the moment
    /// it takes (`broughtIn`).
    func bringingIn<T>(changesFiles: Bool, _ work: () async throws -> T?) async rethrows -> T? {
        guard !busy else { return nil }
        busy = true
        changingFiles = changesFiles
        isBringingIn = true
        defer {
            busy = false
            changingFiles = false
            isBringingIn = false
        }
        return try await work()
    }

    private func broughtIn() async {
        while isBringingIn {
            try? await Task.sleep(for: .milliseconds(20))
            await Task.yield()
        }
    }

    /// Takes the cursor out of the text and waits until the editor has told of everything typed.
    func settleEditor() async {
        guard let madeEditor, madeEditor.isReady else { return }
        if madeEditor.hasFocus { madeEditor.hideKeyboard() }
        _ = await madeEditor.selection()
    }

    /// Puts the open scene into the editor again after its file changed, before anything can be
    /// typed into the old text.
    func reloadEditor() async {
        guard let id = editorSceneID, id == selectedSceneID, book?.hasText(id) == true else { return }
        await openInEditor(id)
    }

    static let busyMessage = "Das ging gerade nicht: Zadur sichert oder gleicht noch ab. Bitte gleich noch einmal."

    /// Tells the writer how something ended that isn't an action of its own (`perform`).
    func say(_ message: String, problem: Bool = false) {
        status = message
        isProblem = problem
        fadeStatus()
    }

    /// Good news goes away by itself after a moment; problems stay until the next action.
    private func fadeStatus() {
        guard !isProblem else { return }
        let shown = status
        Task {
            try? await Task.sleep(for: .seconds(5))
            if status == shown, !busy, !isProblem { status = "" }
        }
    }

    // MARK: Actions

    /// Loads the book at `address`. A book this device already has from there is opened instead,
    /// never replaced: it may hold versions the server hasn't got. Loading goes to a temporary
    /// folder first, so a download that fails or isn't a book leaves nothing behind.
    func loadBook() async {
        await perform("Laden") {
            let address = address.trimmingCharacters(in: .whitespacesAndNewlines), login = sheetLogin
            let credentials = credentials(for: address, login: login)
            let books = localBooks, folder = Self.booksFolder, name = Self.bookName(for: address)
            let existing = try await background {
                books.first { (try? GitRepository.open($0.url))?.originAddress == address }?.url
            }
            if let existing {
                ServerTrust.store.trust(address)
                let book = try await background { try MobileBook(url: existing) }
                try await show(book)
                serverTask = nil
                status = "Das Buch war schon auf diesem Gerät." + (syncsByItself ? "" : " „Abgleichen“ holt Neues vom Server.")
                return
            }
            let book = try await timed("Klonen \(name)") {
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("laden-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: temporary) }
                _ = try GitRepository.clone(from: address, to: temporary, context: RemoteContext(credentials: credentials))
                guard (try? MobileBook(url: temporary)) != nil else { throw NotABook() }
                let destination = Self.freeLocation(for: name, in: folder)
                try FileManager.default.moveItem(at: temporary, to: destination)
                return try MobileBook(url: destination)
            }
            // The server's experiments, as the next sync would bring them in.
            let versions = book.versions()
            try? await book.fetchNotes(credentials: credentials)
            _ = try? await versions.integrateExperiments(remote: GitRepository.remoteName, current: await versions.currentBranch()) {}
            keep(login, for: address)
            ServerTrust.store.trust(address)
            refreshLocalBooks()
            serverTask = nil
            try await show(book)
        }
    }

    /// Starts a book on this device, without a server, and opens its first scene.
    func createBook(title: String) async {
        await perform("Anlegen") {
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines), author = author
            let location = Self.freeLocation(for: Self.folderName(for: title) + ".crea", in: Self.booksFolder)
            let book = try await timed("Buch anlegen") { try MobileBook.create(at: location, title: title.isEmpty ? "Neues Buch" : title, author: author) }
            refreshLocalBooks()
            try await show(book)
            selectedSceneID = book.manifest.sceneIDs.first
            versionSaved()
        }
    }

    /// Gives the open book a server (the address in `address`) and sends it there.
    func connect() async {
        guard let book else { return }
        await persistEditor()
        await perform("Verbinden", keepsText: true) {
            let address = address.trimmingCharacters(in: .whitespacesAndNewlines), login = sheetLogin
            let credentials = credentials(for: address, login: login), author = author
            try await timed("Mit Server verbinden") {
                try book.connect(to: address, author: author, credentials: credentials)
            }
            keep(login, for: address)
            ServerTrust.store.trust(address)
            serverTask = nil
            try await show(book)
            serverState = .done(Date())
            status = "Verbunden. Das Buch und seine ganze Geschichte sind jetzt auch auf dem Server."
        }
    }

    /// Gives the open book's server the address in `address` (`MobileBook.changeServer`), then
    /// syncs.
    func changeServer() async {
        guard let book else { return }
        await persistEditor()
        var changed = false
        await perform("Adresse ändern", keepsText: true) {
            let address = address.trimmingCharacters(in: .whitespacesAndNewlines), login = sheetLogin
            let credentials = credentials(for: address, login: login)
            try await quiet.alone(cancelling: true) {
                try await timed("Neue Serveradresse") { try book.changeServer(to: address, credentials: credentials) }
            }
            keep(login, for: address)
            ServerTrust.store.trust(address)
            record("Neue Serveradresse: \(address)")
            serverTask = nil
            changed = true
        }
        if changed { await sync() }
    }

    /// Opens the server sheet to give the open book's server a new address: over HTTPS, for a
    /// book that came over SSH, with the address it probably has there.
    func askForNewAddress() {
        guard let server = serverAddress else { return }
        address = ServerSheet.isSSH(server) ? ServerSheet.httpsAddress(for: server) : server
        serverTask = .changeAddress
    }

    /// Asks before deleting a book from this device (`deletion`), saying what isn't on the server.
    func askToDelete(_ url: URL) async {
        // What was written last may still be on its way to the server.
        await quiet.stop(url, patience: .seconds(5))
        let work = try? await background { () throws -> (versions: Int, unsavedChanges: Bool, hasServer: Bool) in
            let repository = try GitRepository.open(url)
            let work = try repository.unsentWork()
            return (work.versions, work.unsavedChanges, repository.originAddress != nil)
        }
        let warning: String
        switch work {
        case nil:
            warning = "Ob alles auf dem Server ist, lässt sich nicht feststellen."
        case (_, _, false)?:
            warning = "Es ist auf keinem Server: Das Buch und seine ganze Geschichte sind dann verloren."
        case (0, false, true)?:
            warning = "Alles darin ist auf dem Server; du kannst es wieder laden."
        case (let versions, let unsaved, true)?:
            let parts = [versions == 0 ? nil : versions == 1 ? "1 Version" : "\(versions) Versionen", unsaved ? "ungesicherte Änderungen" : nil]
            warning = "Nicht auf dem Server und dann verloren: " + parts.compactMap { $0 }.joined(separator: " und ") + "."
        }
        deletion = Deletion(url: url, warning: warning)
    }

    func delete(_ url: URL) async {
        await quiet.stop(url)
        do { try FileManager.default.removeItem(at: url) } catch { status = error.localizedDescription }
        refreshLocalBooks()
    }

    func openBook(_ url: URL) async {
        await perform("Öffnen") {
            let book = try await timed("Repository öffnen") { try MobileBook(url: url) }
            try await show(book)
        }
    }

    func closeBook() async {
        await broughtIn()
        await takeSnapshot()
        sendByItself()
        find.finish()
        activeMinutes = []
        stats = nil
        snapshotTimer?.cancel()
        snapshotTimer = nil
        sceneHistory = nil
        showsWiki = false
        wikiPath = []
        wiki = []
        spellCheckTask?.cancel()
        spelling = nil
        ignoredWords = []
        currentHints = []
        showsComments = false
        notes = []
        showsFeedback = false
        feedbackPath = []
        feedback = []
        markedOwnBook = false
        editorSceneID = nil
        editorBody = nil
        status = ""
        openMerge = nil
        quoteConversion = nil
        backups = []
        versionSheet = nil
        experiments = []
        milestones = []
        branch = "main"
        mainBranch = "main"
        branchName = BookVersions.mainVersionName
        signatures = [:]
        stamps = [:]
        signerLabels = [:]
        pendingStamps = 0
        stampProblem = nil
        book = nil
        bookTitle = nil
        hasServer = false
        serverAddress = nil
        serverState = .unknown
        unknownServer = nil
        contents = Contents()
        versions = []
        selectedSceneID = nil
        refreshLocalBooks()
    }

    /// Reads the table of contents (every scene's title and words, as the sidebar shows them).
    func show(_ book: MobileBook) async throws {
        let (contents, versions) = try await timed("Inhaltsverzeichnis (\(book.manifest.sceneIDs.count) Szenen)") {
            try Self.tableOfContents(book)
        }
        self.book = book
        bookTitle = book.title
        let opened = snapshotTimer == nil
        if opened { startSnapshots() }
        loadWiki()
        loadFeedback()
        markedOwnBook = CriticMarkup.OwnBookMark.isSet(in: book.url)
        pushCommentAuthor()
        _ = editor  // the writing pane takes a moment to start: now, not when the first scene opens
        hasServer = book.server != nil
        serverAddress = book.server
        self.contents = contents
        self.versions = versions
        revision += 1
        if let id = selectedSceneID, !book.hasText(id) { selectedSceneID = nil }
        await refreshVersions()
        if opened { syncByItself() }
        Task {
            await loadProofInfo(opened: opened)
            if opened { await backUpIfDue() }
        }
        find.textChanged()
        record("\(book.title): \(contents.totalWords) Wörter, \(contents.chapters.count) Kapitel")
    }

    nonisolated private static func tableOfContents(_ book: MobileBook) throws -> (Contents, [GitCommit]) {
        (contents(of: book, known: [:]), try book.repository.log(limit: 15))
    }

    /// The contents list as the manifest has it; scenes in `known` aren't read again.
    nonisolated private static func contents(of book: MobileBook, known: [String: SceneRow]) -> Contents {
        func row(_ id: String) -> SceneRow {
            if let row = known[id] { return row }
            let scene = try? book.readScene(id)
            return SceneRow(id: id, title: scene?.displayTitle ?? "Fehlt: \(id)",
                            words: scene.map { TextStats.words(in: $0.body) } ?? 0, status: scene?.status)
        }
        func page(_ page: BookPage) -> PageRow { PageRow(scene: row(page.sceneID), kind: page.pageKind) }
        func chapterRow(_ chapter: Chapter, part: String?) -> ChapterRow {
            ChapterRow(id: chapter.id, title: chapter.title, partTitle: part, scenes: chapter.sceneIDs.map(row))
        }
        var contents = Contents(front: book.manifest.front.map(page), back: book.manifest.back.map(page),
                                unplaced: book.unplacedSceneIDs().map(row))
        for node in book.manifest.structure {
            switch node {
            case .chapter(let chapter): contents.chapters.append(chapterRow(chapter, part: nil))
            case .part(let part):
                for (index, chapter) in part.chapters.enumerated() {
                    contents.chapters.append(chapterRow(chapter, part: index == 0 ? part.title : nil))
                }
            }
        }
        return contents
    }

    var firstSceneID: String? { book?.manifest.sceneIDs.first }

    // MARK: Structure (as the Mac's table of contents)

    /// The chapter of the open scene.
    var selectedChapterID: String? { selectedSceneID.flatMap { book?.manifest.chapter(containing: $0)?.id } }

    /// Adds an empty scene after `sceneID` in its chapter (without one: at the end of the book) and opens it.
    func addScene(after sceneID: String?) {
        guard let manifest = book?.manifest,
              let chapterID = sceneID.flatMap({ manifest.chapter(containing: $0)?.id }) ?? manifest.chapters.last?.id
        else { return }
        addScene(toChapter: chapterID, after: sceneID)
    }

    /// Adds an empty scene to the chapter, after `sceneID` (or at its end), and opens it.
    func addScene(toChapter chapterID: String, after sceneID: String? = nil) {
        var added: String?
        changeStructure { added = try $0.addScene(toChapter: chapterID, after: sceneID).id }
        if let added { selectedSceneID = added }
    }

    /// Adds a chapter with one empty scene, named as on the Mac ("Kapitel 4"), and opens the scene.
    func addChapter(after chapterID: String?) {
        var added: String?
        changeStructure { book in added = try book.addChapter(title: book.manifest.newChapterTitle, after: chapterID).sceneIDs.first }
        if let added { selectedSceneID = added }
    }

    /// The writer dragged scenes within a chapter. (The list shows the book's order: it draws a
    /// chapter anew after each change.)
    func moveScenes(inChapter chapterID: String, from offsets: IndexSet, to destination: Int) {
        changeStructure {
            try $0.updateManifest { manifest in
                manifest.updateChapter(chapterID) { chapter in
                    let count = chapter.sceneIDs.count
                    guard offsets.allSatisfy({ $0 < count }), destination <= count else { return }  // an outdated list
                    chapter.sceneIDs.move(fromOffsets: offsets, toOffset: destination)
                }
            }
        }
    }

    func moveScene(_ sceneID: String, toChapter chapterID: String) {
        changeStructure { try $0.updateManifest { $0.moveScene(sceneID, toChapter: chapterID, at: .max) } }
    }

    func moveChapter(_ chapterID: String, by offset: Int) {
        changeStructure { try $0.updateManifest { $0.moveStructureNode(containingChapter: chapterID, by: offset) } }
    }

    /// Removes the chapter; its scenes join the previous one (or the next).
    func removeChapter(_ chapterID: String) {
        changeStructure { try $0.updateManifest { $0.removeChapter(chapterID) } }
    }

    /// Takes the scene out of the book. Side by side, the next scene opens in its place.
    func deleteScene(_ id: String, openingNext: Bool) {
        let order = book?.textOrder ?? []
        let wasOpen = selectedSceneID == id
        changeStructure { try $0.deleteScene(id) }
        guard wasOpen, openingNext, let index = order.firstIndex(of: id) else { return }
        selectedSceneID = order.indices.contains(index + 1) ? order[index + 1] : (index > 0 ? order[index - 1] : nil)
    }

    /// Whether the last version has the scene (otherwise deleting it loses it for good).
    func isSaved(scene id: String) -> Bool { book?.isSaved(scene: id) ?? false }

    func startRenamingScene(_ id: String) {
        renaming = Renaming(kind: .scene, id: id, title: scene(id)?.title ?? "")
    }

    func startRenamingChapter(_ id: String) {
        renaming = Renaming(kind: .chapter, id: id, title: book?.manifest.chapter(withID: id)?.title ?? "")
    }

    func finishRenaming() {
        guard let renaming else { return }
        self.renaming = nil
        let title = renaming.title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch renaming.kind {
        case .chapter:
            guard !title.isEmpty else { return }  // as on the Mac
            changeStructure { try $0.updateManifest { $0.updateChapter(renaming.id) { $0.title = title } } }
        case .scene:
            // Empty: no title; the contents list shows the scene's first words, as on the Mac.
            changeStructure(reading: [renaming.id]) { book in
                var scene = try book.readScene(renaming.id)
                scene.title = title
                try book.writeScene(scene)
            }
            if renaming.id == selectedSceneID { revision += 1 }  // the title above the editor
        }
    }

    /// Changes the structure and shows the new contents list. What's typed needn't be written
    /// first: the editor writes only a scene's text, and not into a scene that was deleted.
    /// `reading`: scenes whose title or words changed.
    func changeStructure(reading changed: Set<String> = [], _ change: (MobileBook) throws -> Void) {
        guard let book else { return }
        guard !busy else {
            // Git is at work on the book's files (a question answered just as a sync began).
            say(Self.busyMessage, problem: true)
            return
        }
        do {
            try change(book)
        } catch {
            status = error.localizedDescription
            isProblem = true
            record("Struktur: \(error.localizedDescription)")
        }
        refreshContents(reading: changed)
    }

    /// Shows the contents list as the book has it now, reading again only the scenes in
    /// `changed` and the open one (its words may have changed while typing).
    func refreshContents(reading changed: Set<String> = []) {
        guard let book else { return }
        bookTitle = book.title
        var known = Dictionary(contents.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in changed { known[id] = nil }
        if let open = selectedSceneID { known[open] = nil }
        contents = Self.contents(of: book, known: known)
        if let id = selectedSceneID, !book.hasText(id) { selectedSceneID = nil }
    }

    /// Who wrote here last, as a suggestion for the writer's name; nil if nobody has put theirs.
    var suggestedAuthor: Author? {
        versions.lazy.filter { $0.email != Author.placeholderEmail }.compactMap { Author(name: $0.author, email: $0.email) }.first
    }

    func scene(_ id: String) -> SceneFile? { try? book?.readScene(id) }

    // MARK: Details (the Mac's Inspector ▸ Details)

    /// Shows a scene's details: title, status, summary and facts, and its chapter's and part's.
    func showDetails(scene id: String) async {
        guard let book, book.hasText(id) else { return }
        await persistEditor()  // the summary's placeholder: the scene's first words as typed
        editor.hideKeyboard()
        details = DetailsTarget(sceneID: id, chapterID: book.manifest.chapter(containing: id)?.id)
    }

    /// Shows a chapter's title and facts, and its part's.
    func showDetails(chapter id: String) {
        editor.hideKeyboard()
        details = DetailsTarget(sceneID: nil, chapterID: id)
    }

    /// The details as the book has them now; nil if the scene or chapter is gone.
    func readDetails(_ target: DetailsTarget) -> Details? {
        book?.details(scene: target.sceneID, chapter: target.chapterID)
    }

    /// Writes what the writer changed since `original` (see `MobileBook.applyDetails`).
    /// False while git works on the book: the sheet tries again when it's done.
    func saveDetails(_ draft: Details, since original: Details) -> Bool {
        guard draft != original else { return true }
        guard book != nil, !busy else { return false }
        changeStructure(reading: draft.sceneID.map { [$0] } ?? []) { try $0.applyDetails(draft, since: original) }
        if draft.sceneTitle != original.sceneTitle, draft.sceneID == selectedSceneID { revision += 1 }  // the title above the editor
        return true
    }

    /// The wiki entry a fact's value names ("[[Hafen]]" or simply "Hafen"), as on the Mac.
    func wikiEntry(for fact: Fact) -> WikiEntry? {
        let name = (fact.linkedTitle ?? fact.value).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return wiki.first { $0.names.contains(name) }
    }

    /// The details sheet has gone: open the wiki entry asked for there.
    func detailsClosed() {
        guard let id = wikiAfterDetails else { return }
        wikiAfterDetails = nil
        showWiki(entry: id)
    }

    // MARK: The editor

    var editor: WebEditor {
        if let madeEditor { return madeEditor }
        let editor = WebEditor()
        editor.textScale = textScale
        editor.onChange = { [weak self] in self?.editorChanged() }
        editor.onActivity = { [weak self] in self?.activeMinutes.insert(Int(Date().timeIntervalSince1970 / 60)) }
        editor.onWords = { [weak self] in self?.editorCounted($0) }
        editor.onOpenWiki = { [weak self] in self?.openWiki($0) }
        editor.onAddToWiki = { [weak self] name, kind in self?.addToWiki(name, kind: kind) }
        editor.helpWithSpelling = { [weak self] range, word, isHint in self?.spellingHelp(range: range, word: word, isHint: isHint) }
        editor.onAllowWord = { [weak self] in self?.allowWord($0) }
        editor.onIgnoreWord = { [weak self] in self?.ignoreWord($0) }
        madeEditor = editor
        return editor
    }

    /// Puts a scene into the editor. The same scene, unchanged on disk, stays as it is (with
    /// the cursor where it was): after a version is saved, say, or the scene is renamed.
    func openInEditor(_ id: String) async {
        guard let book else { return }
        await persistEditor()  // the scene that was open, or what was just typed in this one
        await editor.apply(quotes: book.manifest.quoteStyle.rawValue, language: book.manifest.language)
        do {
            let scene = try book.readScene(id)
            if editorSceneID != id || editorBody != scene.body {
                editorSceneID = id
                editorBody = scene.body
                editorDirty = false
                try await editor.load(scene.body)
                scheduleSpellCheck(after: .zero)
            }
            if let passage = pendingPassage, passage.sceneID == id {
                pendingPassage = nil
                // Beside (on iPhone: above) the inbox, the keyboard would cover what's being worked on.
                Task { await editor.show(from: passage.range.location, to: passage.range.location + passage.range.length, focus: !showsFeedback) }
            }
            await find.sceneShown(id)
        } catch {
            status = error.localizedDescription
            isProblem = true
        }
    }

    /// The book's language or quotation marks changed in its details.
    func bookLanguageChanged() {
        guard let manifest = book?.manifest else { return }
        Task { await editor.apply(quotes: manifest.quoteStyle.rawValue, language: manifest.language) }
        refreshSpellingVocabulary()
    }

    /// The book's publication year, if it has one (for the copyright statement).
    var bookYear: Int? { book?.manifest.year }

    /// Gives the scene a new text in the editor, as one edit that can be undone, and writes it to
    /// disk. False if the editor has another scene: then the file is the caller's to change.
    func replaceInEditor(_ id: String, with text: String) async throws -> Bool {
        guard editorSceneID == id else { return false }
        try await editor.change(to: text)
        editorDirty = true
        await persistEditor()
        return true
    }

    /// Every text of the book in its order as it is now, the open scene's as typed.
    func texts() async -> [(id: String, text: String)] {
        guard let book else { return [] }
        let open = editorSceneID
        let typed = open != nil && editor.isReady ? try? await editor.text() : nil
        return book.textOrder.compactMap { id in
            if id == open, id == editorSceneID, let typed { return (id, typed) }
            return (try? book.readScene(id).body).map { (id, $0) }
        }
    }

    private func editorChanged() {
        editorDirty = true
        find.textChanged()
        scheduleSpellCheck()
        pendingWrite?.cancel()
        pendingWrite = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await persistEditor()
        }
    }

    /// The open scene's words, as the editor counts them while typing.
    private func editorCounted(_ words: Int) {
        guard let id = editorSceneID, contents.rows.first(where: { $0.id == id })?.words != words else { return }
        contents.setWords(words, of: id)
    }

    /// Writes what's typed to disk, now; one write after the other.
    func persistEditor() async {
        pendingWrite?.cancel()
        let previous = writing
        let task = Task {
            await previous?.value
            await writeEditorText()
        }
        writing = task
        await task.value
    }

    private func writeEditorText() async {
        guard editorDirty, let id = editorSceneID, let book else { return }
        editorDirty = false
        let text: String
        do {
            text = try await editor.text()
        } catch {
            editorDirty = true
            status = error.localizedDescription
            isProblem = true
            return
        }
        editorBody = text
        // Not into a scene deleted in the meantime: that would bring it back, outside the book.
        guard book.hasText(id) else { return }
        do {
            // Only the text: the title (front matter) may have changed since the scene was loaded.
            var scene = try book.readScene(id)
            guard scene.body != text else { return }
            scene.body = text
            try book.writeScene(scene)
        } catch {
            status = "Die Szene konnte nicht gesichert werden: \(error.localizedDescription)"
            isProblem = true
        }
    }

    // MARK: Snapshots and a scene's history

    private func startSnapshots() {
        snapshotTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.snapshotInterval)
                guard !Task.isCancelled else { return }
                await self?.takeSnapshot()
            }
        }
    }

    /// Writes what's typed to disk and keeps it as a snapshot: when the app is left, the book
    /// closed, every ten minutes, and before an older text is brought back. Quietly; not while
    /// git is busy with the book (a sync saves a version anyway).
    func takeSnapshot() async {
        await persistEditor()
        await broughtIn()
        guard let book, !busy else { return }
        let url = book.url, author = author ?? book.fallbackAuthor
        do {
            let start = Date()
            if let commit = try await MobileBook.snapshot(of: url, author: author) {
                record(String(format: "Schnappschuss %@: %.3f s", String(commit.prefix(7)), Date().timeIntervalSince(start)))
            }
        } catch {
            record("Schnappschuss fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    struct SceneHistory {
        let sceneID: String
        let title: String
        /// The scene's text now, to compare with.
        let current: String
        let versions: [MobileBook.VersionText]
    }

    /// Reads the open scene's versions and snapshots for the Verlauf (the scene the contents
    /// list has selected: the editor may still be loading it).
    func loadSceneHistory() async {
        await persistEditor()
        guard let book, let id = selectedSceneID, book.hasText(id) else { sceneHistory = nil; return }
        let url = book.url
        do {
            let scene = try book.readScene(id)
            let versions = try await MobileBook.history(ofScene: id, in: url)
            await loadSignatures(for: versions.filter { !$0.isSnapshot }.map(\.commit.hash))
            sceneHistory = SceneHistory(sceneID: id, title: scene.displayTitle, current: scene.body, versions: versions)
        } catch {
            sceneHistory = nil
            record("Verlauf der Szene: \(error.localizedDescription)")
        }
    }

    /// For comparing the open scene with one version of it (and bringing that back).
    func compare(_ scene: SceneFile, with version: MobileBook.VersionText) {
        sceneHistory = SceneHistory(sceneID: scene.id, title: scene.displayTitle, current: scene.body, versions: [version])
    }

    /// Puts an older text of the open scene into the editor, as one edit. What was there before
    /// is kept as a snapshot first, so it stays in the Verlauf. True if it worked.
    func restore(_ version: MobileBook.VersionText) async -> Bool {
        guard let history = sceneHistory, !busy, !changingFiles else { return false }
        if editorSceneID != history.sceneID { await openInEditor(history.sceneID) }
        guard editorSceneID == history.sceneID else { return false }
        await takeSnapshot()
        do {
            try await editor.replaceText(version.text)
            editorDirty = true
            await persistEditor()
            let when = version.commit.date.formatted(date: .abbreviated, time: .shortened)
            status = (version.isSnapshot ? "Schnappschuss vom \(when)" : "Fassung vom \(when)") + " wiederhergestellt. Der Text davor bleibt im Verlauf."
            isProblem = false
            fadeStatus()
            return true
        } catch {
            status = error.localizedDescription
            isProblem = true
            return false
        }
    }

    // MARK: Statistics and the timeline (shared with the Mac: WritingStatsView, StoryTimelineView)

    var unsavedMinutes: Int { activeMinutes.count }

    /// Reads the statistics from all versions (`BookVersions.writingStats`, with libgit2).
    func loadStats() async {
        await persistEditor()
        guard let book else { return }
        let url = book.url
        do {
            let start = Date()
            stats = try await MobileBook.versions(of: url).writingStats(wordCountsFile: WritingStats.wordCountsFile(inBook: url))
            record(String(format: "Statistik: %.3f s", Date().timeIntervalSince(start)))
        } catch {
            record("Statistik: \(error.localizedDescription)")
        }
    }

    /// The book as it is now, for the statistics.
    var statsBook: WritingStatsBook? {
        guard let book else { return nil }
        let scenes = chapters.flatMap(\.scenes)
        return WritingStatsBook(
            manifest: book.manifest, totalWords: totalWords,
            wordCounts: Dictionary(scenes.map { ($0.id, $0.words) }, uniquingKeysWith: { first, _ in first }),
            doneScenes: Set(scenes.filter { $0.status == .done }.map(\.id)),
            lastVersion: versions.first, unsavedMinutes: unsavedMinutes
        )
    }

    /// The book's word goal (it travels with the book).
    func setBookGoal(_ goal: Int?) {
        guard let book, book.manifest.goal != goal else { return }
        changeStructure { try $0.updateManifest { $0.goal = goal } }
    }

    /// Every placed scene with its story time (`Manifest.timeline`), with what's typed.
    func timeline() async -> [TimelineEntry] {
        await persistEditor()
        guard let book else { return [] }
        return book.manifest.timeline { try? book.readScene($0) }
    }

    // MARK: Spelling (the Mac's Spelling.swift, with iOS's dictionaries)

    /// The book's language, its words and the wiki's names, after the book or its wiki was read.
    private func refreshSpellingVocabulary() {
        guard let book else { return }
        let checker = spelling ?? SpellChecker(language: book.manifest.language)
        let language = checker.language
        checker.setLanguage(book.manifest.language)
        if !checker.hasDictionary, spelling == nil || checker.language != language {
            record("Rechtschreibung: iOS hat kein Wörterbuch für „\(book.manifest.language)“")
        }
        spelling = checker
        checker.setAllowed((book.manifest.words ?? []) + wiki.flatMap(\.names) + Array(ignoredWords))
        scheduleSpellCheck(after: .milliseconds(300))
    }

    /// Checks the open scene a moment after typing stops (and right away after loading one).
    private func scheduleSpellCheck(after delay: Duration = .milliseconds(700)) {
        spellCheckTask?.cancel()
        spellCheckTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.checkSpellingNow()
        }
    }

    private func checkSpellingNow() async {
        guard let spelling, let book, editor.isReady else { return }
        guard checkSpelling, editorSceneID != nil, let text = try? await editor.text() else {
            currentHints = []
            await editor.setMisspellings([])
            return
        }
        if spelling.hasDictionary, !spelling.isReady {
            // Just after the device started: look again in a moment (for a minute at most).
            spellingRetries += 1
            if spellingRetries <= 30 { scheduleSpellCheck(after: .seconds(2)) }
            return
        }
        spellingRetries = 0
        let names = SpellingRules.nameParts(wiki.flatMap(\.names) + (book.manifest.words ?? []))
        currentHints = spelling.apostropheHints(in: text, names: names, allowed: Set((book.manifest.words ?? []) + ignoredWords))
        await editor.setMisspellings(spelling.misspellings(in: text), hints: currentHints.map { ($0.range, $0.word) })
    }

    /// What the bar above the keyboard offers for a marked word: suggestions, or a hint's form and reason.
    private func spellingHelp(range: NSRange, word: String, isHint: Bool) -> WebEditor.SpellingHelp? {
        guard checkSpelling, let spelling else { return nil }
        if isHint {
            guard let hint = currentHints.first(where: { $0.range == range && $0.word == word }) else { return nil }
            return WebEditor.SpellingHelp(range: range, word: word, suggestions: [hint.suggestion], reason: hint.reason)
        }
        guard !word.contains(where: \.isWhitespace), spelling.isMisspelled(word) else { return nil }
        return WebEditor.SpellingHelp(range: range, word: word, suggestions: Array(spelling.guesses(for: word).prefix(8)), reason: nil)
    }

    /// Into the book's word list (`words:` in manuscript.yaml): right in this book, on every
    /// device, as on the Mac.
    func allowWord(_ word: String) {
        changeStructure { try $0.updateManifest { $0.allowWord(word) } }
        refreshSpellingVocabulary()
        dropFromSpellingReview(word)
    }

    /// Until the book is closed.
    func ignoreWord(_ word: String) {
        ignoredWords.insert(word)
        refreshSpellingVocabulary()
        dropFromSpellingReview(word)
    }

    // MARK: The wiki

    private var wikiFolder: WikiFolder? { book.map { WikiFolder(book: $0.url) } }

    func loadWiki() {
        wiki = wikiFolder?.entries() ?? []
        pushWikiTerms()
        refreshSpellingVocabulary()
    }

    /// The names the editor underlines; sent once typing in the wiki pauses.
    private func pushWikiTerms() {
        let terms: [[String: Any]] = wiki.flatMap { entry in
            entry.names.map { name in
                [
                    "name": name, "id": entry.id, "title": entry.title, "kind": entry.kind.rawValue,
                    "facts": entry.facts.map { [$0.key, $0.value] }, "summary": entry.summary, "notMeant": entry.notMeant,
                ] as [String: Any]
            }
        }
        wikiTermsTask?.cancel()
        wikiTermsTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await editor.setWikiTerms(terms)
        }
    }

    /// Opens the wiki, with an entry open if given.
    func showWiki(entry id: String? = nil) {
        Task { await persistEditor() }  // "Kommt vor in" reads the scenes from disk
        editor.hideKeyboard()  // else it stays up over the wiki
        wikiPath = id.map { [$0] } ?? []
        showsWiki = true
    }

    private func openWiki(_ id: String) {
        guard wiki.contains(where: { $0.id == id }) else { return }
        showWiki(entry: id)
    }

    /// A name selected in the text gets an entry, or its entry opens if the wiki knows it.
    private func addToWiki(_ name: String, kind: WikiKind) {
        if let entry = createWiki(title: name, kind: kind) { showWiki(entry: entry.id) }
    }

    /// A new entry under that name, or the entry that already has it (title or another name,
    /// ignoring case), as on the Mac.
    func createWiki(title: String, kind: WikiKind) -> WikiEntry? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if let known = wiki.first(where: { $0.names.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) { return known }
        guard let wikiFolder, !changingFiles else { return nil }
        do {
            let entry = try wikiFolder.create(title: name.isEmpty ? kind.newLabel : name, kind: kind)
            loadWiki()
            return entry
        } catch {
            status = error.localizedDescription
            isProblem = true
            return nil
        }
    }

    /// Writes an entry (after typing pauses); false while git is changing the book's files.
    @discardableResult
    func saveWiki(_ entry: WikiEntry) -> Bool {
        guard let wikiFolder, !changingFiles else { return false }
        guard wiki.first(where: { $0.id == entry.id }) != entry else { return true }
        do {
            try wikiFolder.save(entry)
            loadWiki()
            return true
        } catch {
            status = error.localizedDescription
            isProblem = true
            return false
        }
    }

    func deleteWiki(_ entry: WikiEntry) {
        guard let wikiFolder, !changingFiles else { return }
        do {
            try wikiFolder.delete(entry)
        } catch {
            status = error.localizedDescription
            isProblem = true
        }
        wikiPath.removeAll { $0 == entry.id }
        loadWiki()
    }

    /// False for an entry that no version holds yet: deleting it loses it.
    func isSaved(wiki entry: WikiEntry) -> Bool {
        book?.repository.contents(of: entry.path) != nil
    }

    struct Mention: Identifiable {
        let sceneID: String
        let title: String
        let count: Int
        var id: String { sceneID }
    }

    /// The scenes an entry's names occur in, in reading order ("Kommt vor in").
    func mentions(of entry: WikiEntry) -> [Mention] {
        guard let book, let wikiFolder else { return [] }
        return wikiFolder.appearances(of: entry, in: book.manifest.sceneIDs) { try? book.readScene($0).body }
            .map { Mention(sceneID: $0.sceneID, title: contents.title(of: $0.sceneID), count: $0.count) }
    }

    /// Closes the wiki and opens the scene at the name's first mention.
    func open(_ mention: Mention, of entry: WikiEntry) {
        guard let book, let wikiFolder, let body = try? book.readScene(mention.sceneID).body else { return }
        showsWiki = false
        show(wikiFolder.firstMention(of: entry, in: body), in: mention.sceneID)
    }

    /// Opens a scene and shows a passage in it.
    func show(_ range: NSRange?, in sceneID: String) {
        pendingPassage = range.map { (sceneID, $0) }
        if selectedSceneID == sceneID {
            Task { await openInEditor(sceneID) }
        } else {
            selectedSceneID = sceneID
        }
    }

    // MARK: Comments and TODOs

    /// Whose new comments these are when the book is someone else's: the writer's name, unless
    /// it is one of the book's authors (or the book names none). `{>>@Name: …<<}` is the form
    /// for comments from someone else, so the author can tell them apart.
    var commentAuthor: String? { markedOwnBook ? nil : readerName }

    /// The writer's name when it isn't among the book's authors (nil in one's own book).
    var readerName: String? {
        book.flatMap { CriticMarkup.commentAuthor(writer: authorName, bookAuthors: $0.manifest.authors) }
    }

    /// This device marks the book as the writer's own (a pen name): comments carry no name.
    private(set) var markedOwnBook = false

    func setOwnBook(_ own: Bool) {
        guard let book else { return }
        do {
            try CriticMarkup.OwnBookMark.set(own, in: book.url)
        } catch {
            status = error.localizedDescription
        }
        markedOwnBook = CriticMarkup.OwnBookMark.isSet(in: book.url)
        pushCommentAuthor()
    }

    var bookAuthors: String { CriticMarkup.authorsLine(book?.manifest.authors ?? []) }

    func pushCommentAuthor() {
        let name = commentAuthor
        Task { await editor.setCommentAuthor(name) }
    }

    func showComments() {
        editor.hideKeyboard()
        showsComments = true
        Task { await loadNotes() }
    }

    /// The comments' sheet has gone: open the inbox if that was asked for there.
    func commentsClosed() {
        guard feedbackAfterComments else { return }
        feedbackAfterComments = false
        showFeedback()
    }

    /// Reads every text's comments and TODOs (the open one as the editor has it).
    func loadNotes() async {
        await persistEditor()
        guard let book else { notes = []; return }
        notes = book.manifest.textIDs.flatMap { id -> [NoteItem] in
            guard let body = try? book.readScene(id).body else { return [] }
            return CriticMarkup.notes(in: body, sceneID: id, sceneTitle: contents.title(of: id))
        }
    }

    /// Closes the list and shows the comment in its scene.
    func open(_ note: NoteItem) {
        showsComments = false
        show(NSRange(location: note.from, length: note.to - note.from), in: note.sceneID)
    }

    /// "Erledigt": the comment or TODO goes from the text; a commented passage stays as text.
    /// In the open scene as an edit that can be undone. The history keeps it either way.
    func resolve(_ note: NoteItem) async {
        guard let book, !changingFiles else { return }
        await persistEditor()
        do {
            var scene = try book.readScene(note.sceneID)
            guard let body = CriticMarkup.removing(note, from: scene.body) else { return await loadNotes() }  // changed meanwhile
            if note.sceneID == editorSceneID {
                try await editor.replaceRange(from: note.from, to: note.to, with: note.highlighted ?? "")
                editorDirty = true
                await persistEditor()
            } else {
                scene.body = body
                try book.writeScene(scene)
            }
            status = note.kind == .todo ? "TODO erledigt. Im Verlauf bleibt es." : "Kommentar entfernt. Im Verlauf bleibt er."
            isProblem = false
        } catch {
            status = error.localizedDescription
            isProblem = true
        }
        await loadNotes()
    }

    func saveVersion() async {
        guard let book else { return }
        await persistEditor()
        await perform("Version sichern", keepsText: true) {
            let author = author
            let minutes = activeMinutes.count
            let result = try await timed("Version sichern") { try book.saveVersion(author: author, activeMinutes: minutes) }
            if result != nil { activeMinutes.removeAll() }
            status = result.map { "Gesichert: \($0.subject)" } ?? "Nichts Neues zu sichern."
            try await show(book)
            if result != nil { versionSaved() }
        }
    }

    /// Save, fetch, bring in, send: what the Mac calls "Abgleichen". With `login`, from the login
    /// sheet, which is kept once the server takes it.
    func sync(login: ServerLogin? = nil) async {
        guard let book else { return }
        await persistEditor()
        // A book only on this device has nothing to sync with yet: it can get a server.
        guard hasServer, let address = book.server else { serverTask = .connect; return }
        // Books that came over SSH need their HTTPS address first.
        guard !ServerSheet.isSSH(address) else { askForNewAddress(); return }
        // The book may be someone else's, and the server theirs: nothing goes there unasked.
        if let unknown = book.serverAddresses.first(where: { !ServerTrust.store.isTrusted($0) }) { unknownServer = unknown; return }
        await perform("Abgleichen") {
            let credentials = credentials(for: address, login: login), author = author, minutes = activeMinutes.count
            let result: MobileBook.SyncResult
            do {
                result = try await quiet.alone(cancelling: true) {
                    try await book.sync(author: author, activeMinutes: minutes, credentials: credentials)
                }
            } catch {
                serverState = ServerState(error)
                if let error = error as? LoginError { askForLogin(at: address, error.problem, given: login) }
                throw error
            }
            serverState = .done(Date())
            keep(login, for: address)
            loginRequest = nil
            if result.saved != nil { activeMinutes.removeAll() }
            for (label, seconds) in result.timings { record(String(format: "%@: %.3f s", label, seconds)) }
            switch result.integration {
            case .upToDate: status = result.pushed ? "Gesendet." : "Alles auf dem neuesten Stand."
            case .fastForwarded(let count): status = count == 1 ? "1 neue Version vom Server übernommen." : "\(count) neue Versionen vom Server übernommen."
            case .merged: status = Self.mergedStatus
            case .undecided(let merge):
                serverState = .needsMerge
                openMerge = OpenMerge(merge: merge, decisions: MergeNotes(book: book.url).decisions(for: merge) ?? MergeDecisions())
                status = ""
            case .mainWaits:
                serverState = .needsMerge
                status = "Die Hauptfassung hat hier und auf dem Server Neues. In der Hauptfassung bringt „Abgleichen“ beides zusammen."
            }
            let came = result.experiments.updated.count
            if came > 0, openMerge == nil {
                status += came == 1 ? " 1 Experiment vom Server." : " \(came) Experimente vom Server."
            }
            if let warning = result.experiments.warnings.first {
                status = warning
                isProblem = true
                if case .done = serverState { serverState = .problem(warning) }
            }
            try await show(book)
            await reloadEditor()
            if case .merged = result.integration { versionSaved() } else if result.saved != nil { versionSaved() }
        }
    }

    /// The writer knows the server this book names: from now on it's used like any other.
    func trustServer() async {
        unknownServer = nil
        for address in book?.serverAddresses ?? [] { ServerTrust.store.trust(address) }
        await sync()
    }

    /// The writer trusts the certificate in the sheet, for this server.
    func trustCertificate() {
        guard let untrusted = untrustedCertificate else { return }
        ServerCertificates.agree(to: untrusted.certificate, for: untrusted.server)
        record("Zertifikat von \(untrusted.server) angenommen: \(untrusted.certificate.fingerprint)")
        agreedToCertificate = true
        untrustedCertificate = nil
    }

    /// The sheet with the certificate is gone: once the writer agreed, what it was about is
    /// tried again (it may need another sheet, for the login).
    func certificateSheetClosed() async {
        guard agreedToCertificate else { return leaveToTheLine() }
        agreedToCertificate = false
        switch serverTask {
        case .load: await loadBook()
        case .connect: await connect()
        case .changeAddress: await changeServer()
        case nil: await sync(login: loginRequest == nil ? nil : typedLogin)
        }
    }

    /// The writer closed a sheet without doing what it asked for. The line below the contents
    /// goes on reminding, so the message may go: on iPhone it covers that line.
    func leaveToTheLine() {
        if serverTask == nil, loginRequest == nil, isProblem, serverTaskNote != nil { say(status) }
    }

    /// What's in the fields for the login, in either sheet.
    var typedLogin: ServerLogin {
        ServerLogin(name: loginName.trimmingCharacters(in: .whitespacesAndNewlines), password: loginPassword)
    }

    /// Opens the login sheet, with the name this device knows for that server.
    private func askForLogin(at address: String, _ problem: LoginError.Problem, given: ServerLogin?) {
        loginName = given?.name ?? ServerLogins.login(for: address)?.name ?? URLComponents(string: address)?.user ?? ""
        loginPassword = ""
        loginFilledFor = nil
        loginRequest = LoginRequest(address: address, problem: problem)
    }

    // MARK: Merging

    private static let mergedStatus = "Mit dem Server zusammengeführt."

    func choose(_ choice: MergeDecisions.Choice, for conflict: MergeConflict, passage index: Int) {
        openMerge?.decisions.passages[conflict.path, default: [:]][index] = choice
        noteDecisions()
    }

    func choose(_ resolution: ConflictResolution, forWhole conflict: MergeConflict) {
        openMerge?.decisions.wholeFile[conflict.path] = resolution
        noteDecisions()
    }

    private func noteDecisions() {
        guard let book, let openMerge else { return }
        MergeNotes(book: book.url).save(openMerge.decisions, for: openMerge.merge)
    }

    /// Not now: the book is as it was, and the next "Abgleichen" (or adopting) asks again.
    func postponeMerge() {
        guard let source = openMerge?.merge.source else { return }
        openMerge = nil
        switch source {
        case .server:
            // The line below the contents goes on reminding (`serverTaskNote`).
            say("Noch nicht zusammengeführt. „Abgleichen“ macht weiter.")
        case .experiment(_, let name):
            say("„\(name)“ ist nicht übernommen. Die Hauptfassung ist, wie sie war.")
        }
    }

    /// Makes the decided merge a version; the server's is sent back right away.
    func finishMerge() async {
        guard let book, let open = openMerge, open.openCount == 0 else { return }
        await perform("Zusammenführen") {
            let author = author, credentials = credentials(for: book.server ?? "")
            do {
                _ = try await timed("Zusammenführen") { try book.finish(open.merge, open.decisions, author: author) }
            } catch MergeError.outdated {
                openMerge = nil
                throw MergeError.outdated
            }
            openMerge = nil
            try await show(book)
            guard case .server = open.merge.source else {
                if case .experiment(_, let name) = open.merge.source { status = "Experiment „\(name)“ übernommen." }
                versionSaved()
                return
            }
            do {
                _ = try await quiet.alone(cancelling: true) { try await book.push(credentials: credentials) }
            } catch {
                serverState = ServerState(error)
                throw NotSent(reason: error)
            }
            serverState = .done(Date())
            status = Self.mergedStatus
            versionSaved()
        }
    }

    // MARK: Automatic run (measurements)

    /// Launched with `-spikeSteps clone,open,edit,commit,push` (or `pull`, `sync`) and optionally
    /// `-spikeAddress <url>`: runs the steps and appends the timings to
    /// Documents/spike-results.json. See docs/mobile-spike.md. Only in the simulator (see
    /// ZadurMobileApp): `clone` replaces the book of that name.
    func runSpikeIfAsked() async {
        let defaults = UserDefaults.standard
        guard let steps = defaults.string(forKey: "spikeSteps")?.split(separator: ",").map(String.init) else { return }
        await quiet.alone(cancelling: true) { await runSpike(steps) }
    }

    private func runSpike(_ steps: [String]) async {
        let defaults = UserDefaults.standard
        if let address = defaults.string(forKey: "spikeAddress") { self.address = address }
        var results: [String: Any] = ["address": address, "libgit2": LibGit2.version, "started": ISO8601DateFormatter().string(from: Date())]
        var timings: [String: Double] = [:]
        func measure<T>(_ step: String, _ work: @escaping () throws -> T) async throws -> T {
            // Timed on the git queue itself, without the wait for the (busy) main thread.
            let (value, seconds) = try await background { () throws -> (T, TimeInterval) in
                let start = Date()
                let value = try work()
                return (value, Date().timeIntervalSince(start))
            }
            timings[step] = seconds
            record(String(format: "spike %@: %.3f s", step, timings[step]!))
            return value
        }
        do {
            let credentials = credentials(for: address)
            let destination = Self.booksFolder.appendingPathComponent(Self.bookName(for: address))
            let address = address
            var book: MobileBook? = try? MobileBook(url: destination)
            for step in steps {
                switch step {
                case "clone":
                    book = nil
                    try? FileManager.default.removeItem(at: destination)
                    let context = RemoteContext(credentials: credentials)
                    book = try await measure("clone") {
                        try MobileBook(url: destination, repository: GitRepository.clone(from: address, to: destination, context: context))
                    }
                    results["receivedBytes"] = context.receivedBytes
                    results["receivedObjects"] = context.receivedObjects
                case "open":
                    book = try await measure("openRepository") { try MobileBook(url: destination) }
                    let opened = book!
                    let (contents, _) = try await measure("tableOfContents") { try Self.tableOfContents(opened) }
                    results["scenes"] = opened.manifest.sceneIDs.count
                    results["chapters"] = contents.chapters.count
                    results["words"] = contents.totalWords
                case "edit":
                    let opened = try book.orThrow()
                    let id = opened.manifest.sceneIDs[min(defaults.integer(forKey: "spikeScene"), opened.manifest.sceneIDs.count - 1)]
                    var scene = try opened.readScene(id)
                    scene.body += "Auf dem iPad geschrieben am \(Date().formatted(date: .numeric, time: .standard)).\n\n"
                    try opened.writeScene(scene)
                    results["editedScene"] = id
                case "commit":
                    let opened = try book.orThrow()
                    let saved = try await measure("commit") { try opened.saveVersion() }
                    results["commit"] = saved?.commit
                    results["subject"] = saved?.subject
                    results["message"] = try opened.repository.log(limit: 1).first?.message
                case "push":
                    let opened = try book.orThrow()
                    let branch = opened.repository.currentBranch ?? "main"
                    let context = RemoteContext(credentials: credentials)
                    try await measure("push") { try opened.repository.push(["refs/heads/\(branch):refs/heads/\(branch)"], context: context) }
                case "pull":
                    let opened = try book.orThrow()
                    let context = RemoteContext(credentials: credentials)
                    _ = try await measure("fetch") { try opened.repository.fetch(context: context) }
                    let integration = try await measure("integrate") {
                        try opened.integrate()
                    }
                    results["integration"] = "\(integration)"
                    results["head"] = try opened.repository.log(limit: 1).first?.message
                    let id = opened.manifest.sceneIDs[0]
                    results["firstSceneEnding"] = String((try opened.readScene(id)).body.suffix(160))
                case "sync":
                    let opened = try book.orThrow()
                    let result = try await opened.sync(credentials: credentials)
                    for (label, seconds) in result.timings { timings["sync." + label] = seconds }
                    results["integration"] = "\(result.integration)"
                    results["pushed"] = result.pushed
                default:
                    record("spike: unbekannter Schritt \(step)")
                }
            }
            if let book { try await show(book) }
        } catch {
            results["error"] = error.localizedDescription
            record("spike fehlgeschlagen: \(error.localizedDescription)")
        }
        results["steps"] = steps
        results["timings"] = timings
        let url = Self.documents.appendingPathComponent("spike-results.json")
        var all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [[String: Any]] ?? []
        all.append(results)
        if let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
        record("spike fertig")
        // For timed runs from the Mac (`xcrun simctl launch --console-pty …`): quit when done.
        if defaults.bool(forKey: "spikeExit") { exit(0) }
    }
}

/// A little time to finish after the writer leaves the app.
@MainActor
final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    /// `expired`: the time is up, and what's still going on has to stop.
    init(_ label: String, expired: (@MainActor () -> Void)? = nil) {
        task = UIApplication.shared.beginBackgroundTask(withName: label) { [weak self] in
            MainActor.assumeIsolated {
                expired?()
                self?.end()
            }
        }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

private struct NotABook: Error, LocalizedError {
    var errorDescription: String? { "Unter dieser Adresse liegt kein Buch von Zadur (keine \(Manifest.fileName))." }
}

/// A merge that worked, but didn't reach the server.
private struct NotSent: Error, LocalizedError {
    let reason: Error
    var errorDescription: String? { "Zusammengeführt, aber noch nicht gesendet. „Abgleichen“ versucht es noch einmal. (\(reason.localizedDescription))" }
}

private struct NoBook: Error, LocalizedError {
    var errorDescription: String? { "Kein Buch geöffnet" }
}

private extension Optional where Wrapped == MobileBook {
    func orThrow() throws -> MobileBook {
        guard let self else { throw NoBook() }
        return self
    }
}
