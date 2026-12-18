import Foundation
import os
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
            _ = DeviceSigning.register(inBook: url)
            _ = try book.repository.commitAll(message: new.message, author: author ?? .fallback("Zadur"))
            return book
        } catch {
            try? fm.removeItem(at: url)
            throw error
        }
    }

    /// "Sichern unter …", as the Mac's `Book.copy`: the whole book in another place, with every
    /// version, experiment, milestone, note and snapshot. Without `keepServer` the copy forgets
    /// the server. Runs on the app's git queue, so nothing changes the book meanwhile.
    static func copy(_ source: URL, to destination: URL, keepServer: Bool) throws {
        let steps = BookCopy(of: source, to: destination)
        defer { steps.cleanUp() }
        try steps.begin()
        do {
            let repository = try GitRepository.open(steps.staging)
            if let problem = repository.integrityProblem() { throw CopyError.damaged(problem) }
            if !keepServer, repository.originAddress != nil { try repository.removeServer() }
        }
        try steps.finish()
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

    /// Every text of the book in its order, then the scene files it doesn't mention (as on the Mac).
    var textOrder: [String] { manifest.textIDs + unplacedSceneIDs() }

    /// Whether the book has this scene: in a chapter, as a book page, or as a file not placed yet.
    func hasText(_ id: String) -> Bool { manifest.hasText(id) || FileManager.default.fileExists(atPath: sceneURL(id).path) }

    /// Adds a book page (dedication, motto, foreword …): a new scene, titled for its kind, in
    /// front of the story or after it as the kind belongs.
    func addPage(_ kind: PageKind) throws -> SceneFile {
        var scene = SceneFile(id: manifest.newSceneID(avoiding: unplacedSceneIDs()))
        scene.title = kind.title(language: manifest.language)
        try writeScene(scene)
        try updateManifest { $0.insertPage(BookPage(kind, sceneID: scene.id)) }
        return scene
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

    /// Commits everything as a new version, with the Mac's message (`VersionMessage`): a subject
    /// such as `Bearbeitet: „Am Steg“ · +12 Wörter` and the `Crea-` trailers. Returns nil when
    /// nothing changed.
    func saveVersion(author: Author? = nil, activeMinutes: Int? = nil, subject: String? = nil, extraTrailers: [String] = []) throws -> SaveResult? {
        var changed = try repository.changedPaths()
        guard !changed.isEmpty else { return nil }
        if DeviceSigning.register(inBook: url) { changed = try repository.changedPaths() }
        var before: [String: Data] = [:]
        for path in VersionMessage.comparedPaths(changed) { before[path] = repository.contents(of: path) }
        let message = VersionMessage(
            changed: changed, manifest: manifest, before: before, scene: { try? readScene($0) },
            totalWords: totalWords(), activeMinutes: activeMinutes, subject: subject, extraTrailers: extraTrailers
        )
        let commit = try repository.commitAll(message: message.text, author: author ?? fallbackAuthor)
        return SaveResult(commit: commit, subject: message.subject, wordsDelta: message.wordsDelta)
    }

    /// Until the writer has said who they are: the book's first author, as on the Mac.
    var fallbackAuthor: Author { .fallback(manifest.authors.first ?? "Zadur") }

    // MARK: Server

    /// How the server's versions came in.
    enum Integration {
        case upToDate
        case fastForwarded(versions: Int)
        case merged(commit: String)
        /// Both sides changed the same places: the writer decides. Nothing has changed here yet.
        case undecided(BookMerge)
        /// The main version and the server's both have new versions while an experiment is
        /// open: they come together once the main version is open again.
        case mainWaits
    }

    struct SyncResult {
        var saved: SaveResult?
        var integration: Integration = .upToDate
        var experiments = BookVersions.ExperimentSync()
        var pushed = false
        var timings: [(String, TimeInterval)] = []
    }

    /// Where the book is synced; nil while it is only on this device.
    var server: String? { repository.originAddress }

    /// The main version's branch (`main`, or `master` in older books), as `BookVersions.mainBranch`.
    var mainBranch: String {
        for candidate in ["main", "master"] where repository.resolve("refs/heads/\(candidate)") != nil { return candidate }
        return repository.currentBranch ?? "main"
    }

    private var upstream: String { "refs/remotes/\(GitRepository.remoteName)/\(mainBranch)" }

    /// The refs the server had at the last fetch, and what was sent since (`refs/heads/…`,
    /// `refs/tags/…` …) with their commits: which milestones and snapshots it still lacks.
    private var serverRefs: [String: String]? { server(\.refs) }
    /// When the server last answered, since the book was opened.
    var lastContact: Date? { server(\.contact) }

    /// Written on the git queue, read from anywhere.
    private struct KnownServer {
        var refs: [String: String]?
        var contact: Date?
    }
    private let knownServer = OSAllocatedUnfairLock(initialState: KnownServer())
    private func server<T>(_ path: KeyPath<KnownServer, T>) -> T { knownServer.withLockUnchecked { $0[keyPath: path] } }

    /// Remembers what a fetch found on the server.
    private func met(_ there: [String: String]) {
        knownServer.withLock { $0 = KnownServer(refs: there, contact: Date()) }
    }

    /// What ZadurKit does with the book's versions, on this book's own repository handle (the
    /// app's git queue keeps the calls apart).
    func versions(author: Author? = nil) -> BookVersions {
        BookVersions(engine: LibGit2Engine(repository, author: author))
    }

    /// Runs `work` on the app's git queue, where all of the book's git work happens.
    func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            LibGit2Engine.queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    /// The Mac's sync: save what's new here, fetch, bring in the server's main version
    /// (fast-forward or merge) and its experiments (ZadurKit's rules), send what's new here.
    /// With `.undecided` nothing is sent yet.
    func sync(author: Author? = nil, activeMinutes: Int? = nil, credentials: GitCredentials, device: String = DeviceID.current) async throws -> SyncResult {
        var result = SyncResult()
        var start = Date()
        func lap(_ label: String) {
            result.timings.append((label, Date().timeIntervalSince(start)))
            start = Date()
        }
        result.saved = try await onQueue { try self.saveVersion(author: author, activeMinutes: activeMinutes) }
        lap("Version")
        met(try await onQueue { try self.repository.fetch(context: RemoteContext(credentials: credentials)) })
        lap("Holen")
        result.integration = try await onQueue { try self.integrate(author: author) }
        let versions = versions(author: author)
        try await versions.mergeNotes(remote: GitRepository.remoteName, fallbackName: fallbackAuthor.name)
        result.experiments = try await versions.integrateExperiments(remote: GitRepository.remoteName, current: await versions.currentBranch()) {
            _ = try await self.onQueue { try self.saveVersion(author: author) }
        }
        if result.experiments.movedCurrent { try reload() }
        lap("Einarbeiten")
        if case .undecided = result.integration { return result }
        result.pushed = try await push(credentials: credentials, device: device)
        if result.pushed { lap("Senden") }
        return result
    }

    /// Brings in the server's main version, as far as it goes without asking the writer. (Save
    /// a version first.) While an experiment is open, only a main version that is simply behind
    /// moves forward.
    func integrate(author: Author? = nil) throws -> Integration {
        let main = mainBranch
        guard let theirs = repository.resolve(upstream),
              let (ahead, behind) = repository.aheadBehind("refs/heads/\(main)", upstream), behind > 0
        else { return .upToDate }
        guard repository.currentBranch == main else {
            guard ahead == 0 else { return .mainWaits }
            try repository.setReference("refs/heads/\(main)", to: theirs)
            return .fastForwarded(versions: behind)
        }
        guard let ours = repository.resolve("HEAD") else { return .upToDate }
        if ahead == 0 {
            try repository.moveForward(to: theirs, note: "Zadur: vom Server übernommen")
            try reload()
            return .fastForwarded(versions: behind)
        }
        let merge = try BookMerge(repository, ours: ours, theirs: theirs, source: .server(upstream: "\(GitRepository.remoteName)/\(main)"))
        guard merge.conflicts.isEmpty else { return .undecided(merge) }
        return .merged(commit: try finish(merge, MergeDecisions(), author: author))
    }

    /// Makes the merge the book's next version.
    func finish(_ merge: BookMerge, _ decisions: MergeDecisions, author: Author? = nil) throws -> String {
        let commit = try merge.finish(decisions, author: author ?? fallbackAuthor)
        MergeNotes(book: url).forget()
        try reload()
        return commit
    }

    /// Adopting a whole experiment into the main version, which is open: merged in memory by
    /// the Mac's rules, as with the server. Nil if the main version has it all already.
    func adoption(of branch: String, named name: String) throws -> BookMerge? {
        guard let ours = repository.resolve("HEAD"), let theirs = repository.resolve("refs/heads/\(branch)") else {
            throw ExperimentError.noSuchVersion(branch)
        }
        if repository.isAncestor(theirs, of: ours) { return nil }
        return try BookMerge(repository, ours: ours, theirs: theirs, source: .experiment(branch: branch, name: name))
    }

    /// Gives a book that is only on this device a server, and sends it there with its whole
    /// history. The server has to be empty (or have this very book already); otherwise, as on any
    /// failure, the book stays as it was, without a server.
    func connect(to address: String, author: Author? = nil, credentials: GitCredentials, device: String = DeviceID.current) throws {
        guard server == nil else { throw ConnectError.hasServer }
        _ = try saveVersion(author: author)
        try repository.addServer(address)
        do {
            met(try repository.fetch(context: RemoteContext(credentials: credentials)))
            let there = repository.references(matching: "refs/remotes/\(GitRepository.remoteName)/*")
            if !there.isEmpty {
                // Only this book, at most as far as it is here.
                guard there == [upstream], repository.aheadBehind("refs/heads/\(mainBranch)", upstream)?.behind == 0 else { throw ConnectError.notEmpty }
            }
            try pushNow(credentials: credentials, device: device)
            try repository.trackServer(mainBranch)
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
        guard let theirs = repository.resolve("\(namespace)/\(mainBranch)"), let ours = repository.resolve("refs/heads/\(mainBranch)"),
              repository.mergeBase(ours, theirs) != nil
        else { throw ConnectError.otherBook }
        try repository.setServerAddress(address)
    }

    /// Sends what the server doesn't have, as the Mac does (`BookVersions.pushSpecs`): every
    /// branch that is new here or ahead, experiments shelved here, milestones the server lacks,
    /// timestamps, this device's snapshots (Crea spec §9.7; a server may refuse them). False if there was
    /// nothing but snapshots to send.
    func push(credentials: GitCredentials, device: String = DeviceID.current) async throws -> Bool {
        let specs = await versions().pushSpecs(remote: GitRepository.remoteName, device: device, notes: BookVersions.syncedNotes)
        return try await onQueue { try self.send(specs, credentials: credentials) }
    }

    /// `push`, already on the git queue (for `connect`).
    private func pushNow(credentials: GitCredentials, device: String) throws {
        // Only what `pushSpecs` would say for a server that has nothing yet.
        var specs = repository.references(matching: "refs/heads/*").map { "\($0):\($0)" }
        // The server's own notes come in, and go back together with these, at the next sync.
        specs += BookVersions.syncedNotes.filter { repository.resolve($0) != nil && serverRefs?[$0] == nil }.map { "\($0):\($0)" }
        let snapshots = Snapshots.ref(device: device)
        if repository.resolve(snapshots) != nil { specs.append("+\(snapshots):\(snapshots)") }
        _ = try send(specs, credentials: credentials)
    }

    private func send(_ specs: [String], credentials: GitCredentials) throws -> Bool {
        let all = lacking(specs)
        guard !all.isEmpty else { return false }
        let commits = Self.commits(all, in: repository)
        try repository.push(all, context: RemoteContext(credentials: credentials))
        sent(commits)
        return Self.hasNews(all)
    }

    /// `specs` without snapshots the server already has, and with the milestones (tags) it didn't
    /// have at the last fetch; without one, all of them (the server keeps what it has).
    private func lacking(_ specs: [String]) -> [String] {
        let tags = repository.references(matching: "refs/tags/*").filter { serverRefs?[$0] == nil }
        return specs.filter { spec in
            guard spec.hasPrefix("+"), let ref = spec.split(separator: ":").last.map(String.init), let there = serverRefs?[ref] else { return true }
            return repository.resolve(ref)?.hex != there
        } + tags.map { "\($0):\($0)" }
    }

    /// What `specs` send: each ref's commit now (nil: the ref goes from the server). Looked up
    /// before sending: what's written meanwhile is sent the next time.
    private static func commits(_ specs: [String], in repository: GitRepository) -> [String: String?] {
        var commits: [String: String?] = [:]
        for ref in specs.compactMap({ $0.split(separator: ":").last.map(String.init) }) { commits.updateValue(repository.resolve(ref)?.hex, forKey: ref) }
        return commits
    }

    private func sent(_ commits: [String: String?]) {
        knownServer.withLock { known in
            for (ref, commit) in commits { known.refs?[ref] = commit }
        }
    }

    /// Whether more than snapshots is sent.
    private static func hasNews(_ specs: [String]) -> Bool { specs.contains { !$0.contains("refs/crea/") } }

    @discardableResult
    static func measure<T>(_ label: String, _ timings: inout [(String, TimeInterval)], _ body: () throws -> T) rethrows -> T {
        let start = Date()
        defer { timings.append((label, Date().timeIntervalSince(start))) }
        return try body()
    }
}

// MARK: - Syncing by itself

/// The steps of a sync that goes on beside the writing (`QuietSync`). The server is talked to on
/// a queue and a repository handle of their own: while it doesn't answer, versions are saved and
/// scenes read as ever. That's safe, as with two git programs at once: a fetch only adds objects
/// and moves the server's refs, which nothing else here does meanwhile (`QuietSync.alone`).
extension MobileBook {
    private static let network = DispatchQueue(label: "zadur.server", qos: .userInitiated)

    private func beside<T>(_ work: @escaping (GitRepository) throws -> T) async throws -> T {
        let url = url
        return try await withCheckedThrowingContinuation { continuation in
            Self.network.async { continuation.resume(with: Result { try work(try GitRepository.open(url)) }) }
        }
    }

    /// Every address a sync talks to.
    var serverAddresses: [String] { repository.serverAddresses }

    /// Fetches what the server has. The book stays as it is.
    func look(author: Author? = nil, context: RemoteContext) async throws {
        let there = try await beside { try $0.fetch(context: context, prunes: false) }
        try await onQueue {
            self.repository.forgetBranches(notIn: there)
            self.met(there)
        }
        try await versions(author: author).mergeNotes(remote: GitRepository.remoteName, fallbackName: fallbackAuthor.name)
    }

    /// Sends what's new here (as `push`). False if there was nothing but snapshots to send.
    func sendBeside(context: RemoteContext, device: String = DeviceID.current) async throws -> Bool {
        let specs = try await unsent(device: device)
        guard !specs.isEmpty else { return false }
        let commits = try await beside { repository in
            let commits = Self.commits(specs, in: repository)
            try repository.push(specs, context: context)
            return commits
        }
        try await onQueue { self.sent(commits) }
        return Self.hasNews(specs)
    }

    private func unsent(device: String) async throws -> [String] {
        let specs = await versions().pushSpecs(remote: GitRepository.remoteName, device: device, notes: BookVersions.syncedNotes)
        return try await onQueue { self.lacking(specs) }
    }

    /// Whether the server was seen since the book was opened, and has everything.
    func isAllSent(device: String = DeviceID.current) async -> Bool {
        guard lastContact != nil else { return false }
        return (try? await unsent(device: device))?.isEmpty == true
    }

    /// How the book stands to the server, as of the last look.
    struct Standing: Equatable {
        /// The main version or an experiment has new versions on the server.
        var serverHasNew = false
        /// The main version has new versions both here and on the server.
        var needsMerge = false
        /// An experiment has: it isn't synced for now.
        var warning: String?
    }

    func standing() async -> Standing {
        let versions = versions(), main = await versions.mainBranch()
        var standing = Standing()
        for (branch, relation) in await branches(versions) {
            switch relation {
            case .behind: standing.serverHasNew = true
            case .diverged where branch == main: standing.needsMerge = true
            case .diverged: standing.warning = await versions.wentOnApart(branch)
            case .same, .ahead: break
            }
        }
        return standing
    }

    private func branches(_ versions: BookVersions) async -> [(branch: String, relation: BookVersions.Relation)] {
        let names = (try? await onQueue { self.repository.references(matching: "refs/heads/*") }) ?? []
        var found: [(String, BookVersions.Relation)] = []
        for name in names {
            let branch = String(name.dropFirst("refs/heads/".count))
            found.append((branch, await versions.relation(name, "refs/remotes/\(GitRepository.remoteName)/\(branch)")))
        }
        return found
    }

    /// Whether the open version is simply behind the server's: bringing it in changes the scenes' files.
    func isOpenVersionBehind() async -> Bool {
        let versions = versions(), open = await versions.currentBranch()
        guard case .behind = await versions.relation("refs/heads/\(open)", "refs/remotes/\(GitRepository.remoteName)/\(open)") else { return false }
        return true
    }

    /// What came in from the server.
    struct Arrival: Equatable {
        /// Versions of the main version.
        var versions = 0
        var experiments: [String] = []
    }

    /// Brings in what's simply ahead on the server: the main version and experiments move
    /// forward, new experiments come along. Nothing is saved or merged (`sync` does that, when
    /// the writer asks), so the files must be as last saved if the open version is behind.
    func bringIn(author: Author? = nil) async throws -> Arrival {
        let versions = versions(author: author)
        var arrival = Arrival()
        let main = await versions.mainBranch()
        if case .behind = await versions.relation("refs/heads/\(main)", "refs/remotes/\(GitRepository.remoteName)/\(main)") {
            let integration = try await onQueue { try self.integrate(author: author) }
            if case .fastForwarded(let count) = integration { arrival.versions = count }
        }
        let synced = try await versions.integrateExperiments(remote: GitRepository.remoteName, current: await versions.currentBranch()) {}
        if synced.movedCurrent { try reload() }
        arrival.experiments = synced.updated
        return arrival
    }
}

// MARK: - Signatures and timestamps

extension MobileBook {
    /// The book's receipts and timestamps (ZadurKit's `BookStamps`), with libgit2.
    func stamps(author: Author? = nil) -> BookStamps {
        BookStamps(engine: LibGit2Engine(repository, author: author), url: url, fallbackName: fallbackAuthor.name)
    }

    /// The signature on each version: SSH keys by those the book knows (`signers/`) and this
    /// device's own, certificates by iOS's roots.
    func signatures(of commits: [String]) async -> [String: SignatureInfo] {
        var keys = BookSigners(inBook: url).all().map(\.key)
        if let own = DeviceSigning.current?.publicKey { keys.append(own) }
        return await LibGit2Engine(repository).signatures(of: commits, knownKeys: keys)
    }

    /// Fetches the notes of a book that was just loaded (a clone brings only branches and tags).
    func fetchNotes(credentials: GitCredentials) async throws {
        met(try await onQueue { try self.repository.fetch(context: RemoteContext(credentials: credentials)) })
        try await versions().mergeNotes(remote: GitRepository.remoteName, fallbackName: fallbackAuthor.name)
    }
}

// MARK: - Snapshots and a scene's history

extension MobileBook {
    /// Keeps what's typed as a snapshot on this device's hidden ref, as the Mac does
    /// (`BookVersions.snapshot`, Crea spec §9.6). Returns the snapshot, or nil if nothing is new.
    static func snapshot(of url: URL, device: String = DeviceID.current, author: Author) async throws -> String? {
        try await versions(of: url, author: author).snapshot(device: device, fallbackName: author.name)
    }

    /// One state of a scene (ZadurKit's `SceneVersion`) with its prose, read when the Verlauf opens.
    struct VersionText: Identifiable {
        let version: SceneVersion
        /// The scene's prose then (without its front matter).
        let text: String
        var commit: GitCommit { version.commit }
        var isSnapshot: Bool { version.isSnapshot }
        var id: String { version.id }
    }

    /// A scene's saved versions and this device's snapshots since the last version (what the
    /// Mac's Verlauf lists, `BookVersions.history`), newest first.
    static func history(ofScene id: String, in url: URL, device: String = DeviceID.current, limit: Int = 60) async throws -> [VersionText] {
        let versions = try versions(of: url)
        var result: [VersionText] = []
        for version in try await versions.history(ofScene: id, device: device, limit: limit) {
            if let text = await versions.text(of: version) { result.append(VersionText(version: version, text: text)) }
        }
        return result
    }

    /// What ZadurKit does with the book's versions, with libgit2.
    static func versions(of url: URL, author: Author? = nil) throws -> BookVersions {
        BookVersions(engine: LibGit2Engine(try GitRepository.open(url), author: author))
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
