import Foundation
import ZadurKit

/// An open `.crea` book on iPad or iPhone: the Mac's `Book`, with libgit2 in place of the git
/// program. Reading and writing scenes and the version messages follow ZadurCore's `Book`
/// (`saveVersion`), so the Mac can't tell these versions from its own.
final class MobileBook {
    static let scenesFolder = SceneFile.folder
    static let trailerPrefix = "Crea-"

    let url: URL
    let repository: GitRepository
    private(set) var manifest: Manifest

    init(url: URL) throws {
        self.url = url
        repository = try GitRepository.open(url)
        manifest = try Self.readManifest(url)
    }

    init(url: URL, repository: GitRepository) throws {
        self.url = url
        self.repository = repository
        manifest = try Self.readManifest(url)
    }

    /// Starts a book at `url`, as the Mac's `Book.create` does: one chapter with one empty scene,
    /// and that as the first version. No server: it can be added later (`connect`).
    static func create(at url: URL, title: String, author: Author?) throws -> MobileBook {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        do {
            let new = Manifest.newBook(title: title, author: author?.name ?? "")
            try fm.createDirectory(at: url.appendingPathComponent(scenesFolder), withIntermediateDirectories: true)
            try Data(new.manifest.yaml().utf8).write(to: url.appendingPathComponent(Manifest.fileName))
            try Data(Manifest.gitignore.utf8).write(to: url.appendingPathComponent(".gitignore"))
            let book = try MobileBook(url: url, repository: GitRepository.create(at: url))
            try Data(new.scene.serialized().utf8).write(to: book.sceneURL(new.scene.id))
            _ = try book.repository.commitAll(message: new.message, author: author ?? .fallback("Zadur"))
            return book
        } catch {
            try? fm.removeItem(at: url)
            throw error
        }
    }

    private static func readManifest(_ url: URL) throws -> Manifest {
        let data = try Data(contentsOf: url.appendingPathComponent(Manifest.fileName))
        return try Manifest.parse(String(decoding: data, as: UTF8.self))
    }

    func reload() throws { manifest = try Self.readManifest(url) }

    var title: String { manifest.title }

    // MARK: Scenes

    func sceneURL(_ id: String) -> URL {
        url.appendingPathComponent(Self.scenesFolder).appendingPathComponent("\(id).md")
    }

    func readScene(_ id: String) throws -> SceneFile {
        SceneFile.parse(id: id, text: String(decoding: try Data(contentsOf: sceneURL(id)), as: UTF8.self))
    }

    /// Writes the scene only if its bytes differ from what's on disk. Returns true if written.
    @discardableResult
    func writeScene(_ scene: SceneFile) throws -> Bool {
        let data = Data(scene.serialized().utf8)
        if FileManager.default.contents(atPath: sceneURL(scene.id).path) == data { return false }
        try data.write(to: sceneURL(scene.id), options: .atomic)
        return true
    }

    func words(ofScene id: String) -> Int {
        (try? readScene(id)).map { TextStats.words(in: $0.body) } ?? 0
    }

    func totalWords() -> Int {
        manifest.sceneIDs.reduce(0) { $0 + words(ofScene: $1) }
    }

    // MARK: Structure (as the Mac's `Book`)

    /// Changes the structure and writes `book.yaml`, if that changes it.
    func updateManifest(_ change: (inout Manifest) -> Void) throws {
        var changed = manifest
        change(&changed)
        let target = url.appendingPathComponent(Manifest.fileName)
        let data = Data(changed.yaml().utf8)
        if FileManager.default.contents(atPath: target.path) != data { try data.write(to: target, options: .atomic) }
        manifest = changed
    }

    /// Scene files in scenes/ that the manifest doesn't mention, neither in a chapter nor as a book page.
    func unplacedSceneIDs() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(Self.scenesFolder).path)) ?? []
        let known = Set(manifest.sceneIDs + manifest.pageSceneIDs)
        return files.filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }.filter { !known.contains($0) }.sorted()
    }

    /// Adds an empty scene to `chapterID`, after `afterSceneID` (or at the end).
    func addScene(toChapter chapterID: String, after afterSceneID: String? = nil) throws -> SceneFile {
        let scene = SceneFile(id: manifest.newSceneID(avoiding: unplacedSceneIDs()))
        try writeScene(scene)
        if !FileManager.default.fileExists(atPath: sceneURL(scene.id).path) { try Data().write(to: sceneURL(scene.id)) }
        try updateManifest { $0.insertScene(scene.id, inChapter: chapterID, after: afterSceneID) }
        return scene
    }

    /// Adds a chapter with one empty scene after `afterChapterID` (or at the end).
    func addChapter(title: String, after afterChapterID: String?) throws -> Chapter {
        let sceneID = manifest.newSceneID(avoiding: unplacedSceneIDs())
        try Data().write(to: sceneURL(sceneID))
        let chapter = Chapter(id: manifest.newChapterID(), title: title, sceneIDs: [sceneID])
        try updateManifest { $0.insertChapter(chapter, after: afterChapterID) }
        return chapter
    }

    /// Removes a scene from the book. The file is deleted; every saved version stays in the history.
    func deleteScene(_ id: String) throws {
        try updateManifest { $0.removeScene(id) }
        try? FileManager.default.removeItem(at: sceneURL(id))
    }

    /// Whether the last saved version has this scene, so deleting it loses at most what's new since.
    func isSaved(scene id: String) -> Bool {
        repository.contents(of: "\(Self.scenesFolder)/\(id).md") != nil
    }

    // MARK: Saving versions

    struct SaveResult: Equatable {
        let commit: String
        let subject: String
        let wordsDelta: Int
    }

    /// Commits everything as a new version, with the Mac's message: a subject such as
    /// `Bearbeitet: „Am Steg“ · +12 Wörter` and the trailers `Crea-Words`, `Crea-Words-Delta`,
    /// `Crea-Active-Minutes` and `Crea-Scenes`. Returns nil when nothing changed.
    /// (Port of ZadurCore's `Book.saveVersion`.)
    func saveVersion(author: Author? = nil, activeMinutes: Int? = nil) throws -> SaveResult? {
        let changed = try repository.changedPaths()
        guard !changed.isEmpty else { return nil }

        var edited: [String] = [], added: [String] = [], removed: [String] = []
        var delta = 0
        var structureChanged = false, feedbackChanged = false, wikiChanged = false
        var signersChanged = false, wordsChanged = false
        var touchedScenes: [String] = []

        for path in Set(changed).sorted() {
            if path == Manifest.fileName {
                // Only the spelling word list changed? Then say so instead of "Struktur geändert".
                let before = repository.contents(of: Manifest.fileName).flatMap { try? Manifest.parse(String(decoding: $0, as: UTF8.self)) }
                var comparable = manifest
                comparable.words = before?.words
                if let before, comparable == before { wordsChanged = true } else { structureChanged = true }
                continue
            }
            if path.hasPrefix("feedback/") { feedbackChanged = true; continue }
            if path.hasPrefix("wiki/") { wikiChanged = true; continue }
            if path.hasPrefix("signers/") { signersChanged = true; continue }
            guard path.hasPrefix(Self.scenesFolder + "/"), path.hasSuffix(".md") else { continue }
            let id = String(path.dropFirst(Self.scenesFolder.count + 1).dropLast(3))
            touchedScenes.append(id)

            let before = repository.contents(of: path).map { SceneFile.parse(id: id, text: String(decoding: $0, as: UTF8.self)) }
            let now = try? readScene(id)
            delta += (now.map { TextStats.words(in: $0.body) } ?? 0) - (before.map { TextStats.words(in: $0.body) } ?? 0)
            switch (before, now) {
            case (nil, let now?): added.append(now.displayTitle)
            case (let before?, nil): removed.append(before.displayTitle)
            case (_, let now?): edited.append(now.displayTitle)
            default: break
            }
        }

        var parts: [String] = []
        if !edited.isEmpty { parts.append("Bearbeitet: " + Self.list(edited)) }
        if !added.isEmpty { parts.append("Neu: " + Self.list(added)) }
        if !removed.isEmpty { parts.append("Entfernt: " + Self.list(removed)) }
        if structureChanged { parts.append("Struktur geändert") }
        if feedbackChanged { parts.append("Feedback") }
        if wikiChanged { parts.append("Wiki") }
        if signersChanged { parts.append("Signatur-Schlüssel") }
        if wordsChanged { parts.append("Wörterbuch") }
        if parts.isEmpty { parts.append("Sonstige Änderungen") }
        if delta != 0 { parts.append(Self.signed(delta) + " Wörter") }
        let subject = parts.joined(separator: " · ")

        var trailers = ["Crea-Words: \(totalWords())", "Crea-Words-Delta: \(Self.signed(delta))"]
        if let activeMinutes, activeMinutes > 0 { trailers.append("Crea-Active-Minutes: \(activeMinutes)") }
        if !touchedScenes.isEmpty { trailers.append("Crea-Scenes: \(touchedScenes.joined(separator: ","))") }

        let commit = try repository.commitAll(
            message: subject + "\n\n" + trailers.joined(separator: "\n") + "\n",
            author: author ?? fallbackAuthor
        )
        return SaveResult(commit: commit, subject: subject, wordsDelta: delta)
    }

    /// Until the writer has said who they are: the book's first author, as on the Mac.
    var fallbackAuthor: Author { .fallback(manifest.authors.first ?? "Zadur") }

    static func list(_ titles: [String]) -> String {
        let quoted = titles.map { "„\($0)“" }
        guard quoted.count > 3 else { return quoted.joined(separator: ", ") }
        return quoted.prefix(2).joined(separator: ", ") + " und \(quoted.count - 2) weitere"
    }

    static func signed(_ n: Int) -> String { n > 0 ? "+\(n)" : "\(n)" }

    // MARK: Server

    /// How the server's versions came in.
    enum Integration {
        case upToDate
        case fastForwarded(versions: Int)
        case merged(commit: String)
        /// Both sides changed the same places: the writer decides. Nothing has changed here yet.
        case undecided(ServerMerge)
    }

    struct SyncResult {
        var saved: SaveResult?
        var integration: Integration = .upToDate
        var pushed = false
        var timings: [(String, TimeInterval)] = []
    }

    /// Where the book is synced; nil while it is only on this device.
    var server: String? { repository.originAddress }

    private var branch: String { repository.currentBranch ?? "main" }
    private var upstream: String { "refs/remotes/\(GitRepository.remoteName)/\(branch)" }

    /// Like the Mac's sync, reduced to the main version: save what's new here, fetch, bring in
    /// the server's versions (fast-forward or merge), send what's new here. With `.undecided`
    /// nothing is sent yet.
    func sync(author: Author? = nil, credentials: GitCredentials, device: String = DeviceID.current) throws -> SyncResult {
        var result = SyncResult()
        result.saved = try Self.measure("Version", &result.timings) { try saveVersion(author: author) }
        try Self.measure("Holen", &result.timings) { try repository.fetch(context: RemoteContext(credentials: credentials)) }
        result.integration = try Self.measure("Einarbeiten", &result.timings) { try integrate(author: author) }
        if case .undecided = result.integration { return result }
        let start = Date()
        result.pushed = try push(credentials: credentials, device: device)
        if result.pushed { result.timings.append(("Senden", Date().timeIntervalSince(start))) }
        return result
    }

    /// Brings in the server's versions, as far as they go without asking the writer. (Save a
    /// version first.)
    func integrate(author: Author? = nil) throws -> Integration {
        guard let ours = repository.resolve("HEAD"), let theirs = repository.resolve(upstream),
              let (ahead, behind) = repository.aheadBehind("HEAD", upstream), behind > 0
        else { return .upToDate }
        if ahead == 0 {
            try repository.moveForward(to: theirs, note: "Zadur: vom Server übernommen")
            try reload()
            return .fastForwarded(versions: behind)
        }
        let merge = try ServerMerge(repository, ours: ours, theirs: theirs, upstream: "\(GitRepository.remoteName)/\(branch)")
        guard merge.conflicts.isEmpty else { return .undecided(merge) }
        return .merged(commit: try finish(merge, MergeDecisions(), author: author))
    }

    /// Makes the merge the book's next version.
    func finish(_ merge: ServerMerge, _ decisions: MergeDecisions, author: Author? = nil) throws -> String {
        let commit = try merge.finish(decisions, author: author ?? fallbackAuthor)
        MergeNotes(book: url).forget()
        try reload()
        return commit
    }

    /// Gives a book that is only on this device a server, and sends it there with its whole
    /// history. The server has to be empty (or have this very book already); otherwise, as on any
    /// failure, the book stays as it was, without a server.
    func connect(to address: String, author: Author? = nil, credentials: GitCredentials, device: String = DeviceID.current) throws {
        guard server == nil else { throw ConnectError.hasServer }
        _ = try saveVersion(author: author)
        try repository.addServer(address)
        do {
            try repository.fetch(context: RemoteContext(credentials: credentials))
            let there = repository.references(matching: "refs/remotes/\(GitRepository.remoteName)/*")
            if !there.isEmpty {
                // Only this book, at most as far as it is here.
                guard there == [upstream], repository.aheadBehind("HEAD", upstream)?.behind == 0 else { throw ConnectError.notEmpty }
            }
            _ = try push(credentials: credentials, device: device)
            try repository.trackServer(branch)
        } catch {
            try? repository.removeServer()
            throw error
        }
    }

    /// Gives the book's server a new address: the same book reached another way, say over HTTPS
    /// instead of SSH, or after the server moved. Only if this book is there (its history meets
    /// this one's); otherwise the old address stays. The next sync brings in and sends what's new.
    func changeServer(to address: String, credentials: GitCredentials) throws {
        let namespace = "refs/zadur/peek"
        defer { for name in repository.references(matching: namespace + "/*") { try? repository.deleteReference(name) } }
        try repository.peek(at: address, into: namespace, context: RemoteContext(credentials: credentials))
        guard let theirs = repository.resolve("\(namespace)/\(branch)"), let ours = repository.resolve("HEAD"),
              repository.mergeBase(ours, theirs) != nil
        else { throw ConnectError.otherBook }
        try repository.setServerAddress(address)
    }

    /// Sends what the server doesn't have; false if there's nothing. This device's snapshots go
    /// along, as the Mac sends its own (Crea spec §9.7); a server may refuse them.
    func push(credentials: GitCredentials, device: String = DeviceID.current) throws -> Bool {
        guard repository.aheadBehind("HEAD", upstream)?.ahead ?? 1 > 0 else { return false }
        var refspecs = ["refs/heads/\(branch):refs/heads/\(branch)"]
        let snapshots = Snapshots.ref(device: device)
        if repository.resolve(snapshots) != nil { refspecs.append("+\(snapshots):\(snapshots)") }
        try repository.push(refspecs, context: RemoteContext(credentials: credentials))
        return true
    }

    @discardableResult
    static func measure<T>(_ label: String, _ timings: inout [(String, TimeInterval)], _ body: () throws -> T) rethrows -> T {
        let start = Date()
        defer { timings.append((label, Date().timeIntervalSince(start))) }
        return try body()
    }
}

// MARK: - Snapshots and a scene's history

extension MobileBook {
    /// Keeps what isn't in a version yet as a snapshot (Crea spec §9.6), as the Mac does when it
    /// goes into the background: a commit on `refs/crea/snapshots/<device>` that no branch points
    /// to, after the device's previous snapshot while that still builds on the last version.
    /// Index, files and branches stay as they are. Nil if there's nothing new to keep.
    ///
    /// Opens the book's repository anew, so it may run while the app reads the book elsewhere.
    @discardableResult
    static func snapshot(of url: URL, device: String = DeviceID.current, author: Author) throws -> String? {
        let repository = try GitRepository.open(url)
        guard let head = repository.resolve("HEAD") else { return nil }
        let ref = Snapshots.ref(device: device)
        let tree = try repository.workingTree()
        let previous = repository.resolve(ref)
        if tree.hex == repository.find("HEAD^{tree}")?.hex || (previous != nil && tree.hex == repository.find("\(ref)^{tree}")?.hex) {
            return nil
        }
        let parent = previous.flatMap { repository.isAncestor(head, of: $0) ? $0 : nil } ?? head
        let commit = try repository.commit(tree: tree, parent: parent, message: Snapshots.message(device: device), author: author)
        try repository.setReference(ref, to: commit)
        return commit.hex
    }

    /// One state of a scene: a version, or a snapshot of this device's.
    struct SceneVersion: Identifiable {
        let commit: GitRepository.Commit
        let isSnapshot: Bool
        /// The scene's prose then (without its front matter).
        let text: String
        var id: String { commit.hash }
    }

    /// A scene's saved versions and this device's snapshots since the last version (what the
    /// Mac's Verlauf lists), newest first.
    static func history(ofScene id: String, in url: URL, device: String = DeviceID.current) throws -> [SceneVersion] {
        let repository = try GitRepository.open(url)
        let path = "\(scenesFolder)/\(id).md"
        func states(_ commits: [GitRepository.Commit], snapshots: Bool) -> [SceneVersion] {
            commits.compactMap { commit in
                repository.contents(of: path, at: commit.hash).map {
                    SceneVersion(commit: commit, isSnapshot: snapshots, text: SceneFile.parse(id: id, text: String(decoding: $0, as: UTF8.self)).body)
                }
            }
        }
        let ref = Snapshots.ref(device: device)
        let snapshots = repository.resolve(ref) == nil ? [] : try repository.log(of: path, from: ref, hiding: "HEAD")
        let versions = try repository.log(of: path, from: "HEAD")
        // Stable: at the same second, the snapshot (made after) comes first.
        return (states(snapshots, snapshots: true) + states(versions, snapshots: false))
            .enumerated().sorted { ($0.element.commit.date, -$0.offset) > ($1.element.commit.date, -$1.offset) }.map(\.element)
    }
}

/// A short random ID for this device, naming its snapshots (as the Mac's `DeviceID`).
enum DeviceID {
    static var current: String {
        if let id = UserDefaults.standard.string(forKey: "ZadurDeviceID") { return id }
        let id = ZadurID.make()
        UserDefaults.standard.set(id, forKey: "ZadurDeviceID")
        return id
    }
}

enum ConnectError: Error, LocalizedError {
    case hasServer
    case notEmpty
    case otherBook

    var errorDescription: String? {
        switch self {
        case .hasServer: "Dieses Buch hat schon einen Server."
        case .notEmpty: "Auf dem Server liegt schon etwas anderes. Lege dort ein leeres Repository an (ohne README) und gib dessen Adresse an."
        case .otherBook: "Unter dieser Adresse liegt nicht dieses Buch."
        }
    }
}
