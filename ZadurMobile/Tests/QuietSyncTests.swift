import Darwin
import XCTest
@testable import ZadurMobile
import ZadurKit

/// Syncing by itself: what comes in and goes out when a book opens, after saving and on closing,
/// and what waits for the writer. Two devices, each with a folder, and a server in a third.
@MainActor
final class QuietSyncTests: XCTestCase {
    private var folder: URL!
    private var model: AppModel!
    private var server: URL!
    private var first = ""
    private var before = (backups: false, syncs: true, trust: ServerTrust.store)
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private let none = GitCredentials()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("quiet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = AppModel()
        before = (model.backupSettings.automatic, model.syncsByItself, ServerTrust.store)
        ServerTrust.store = MemoryServerTrust()
        model.backupSettings.automatic = false
        model.syncsByItself = true
        server = folder.appendingPathComponent("server.git")
        _ = try GitRepository.create(at: server, bare: true)
        let book = try MobileBook.create(at: here, title: "Sommer", author: author)
        first = book.manifest.sceneIDs[0]
        try write("Lene kam an.\n", to: first, of: book)
        try book.connect(to: server.path, author: author, credentials: none)
        ServerTrust.store.trust(server.path)
    }

    override func tearDown() async throws {
        if model.bookTitle != nil { await model.closeBook() }
        await model.quiet.finish()
        model.backupSettings.automatic = before.backups
        model.syncsByItself = before.syncs
        ServerTrust.store = before.trust
        LibGit2.setTimeouts(connecting: 10, waiting: 60)
        model = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private var here: URL { folder.appendingPathComponent("Hier.crea") }

    private func write(_ text: String, to id: String, of book: MobileBook) throws {
        var scene = try book.readScene(id)
        scene.body = text
        try book.writeScene(scene)
    }

    /// Another device writes: loads the book the first time, saves versions, and sends them.
    private func elsewhere(_ text: String, in id: String? = nil) async throws {
        let place = folder.appendingPathComponent("Dort.crea")
        if !FileManager.default.fileExists(atPath: place.path) {
            _ = try GitRepository.clone(from: server.path, to: place, context: RemoteContext(credentials: none))
        }
        let book = try MobileBook(url: place)
        _ = try await book.sync(author: author, credentials: none, device: "dort")
        try write(text, to: id ?? first, of: book)
        _ = try await book.sync(author: author, credentials: none, device: "dort")
    }

    /// Opens the book here, with its first scene in the editor, and lets it sync.
    private func open() async throws {
        await model.openBook(here)
        XCTAssertEqual(model.bookTitle, "Sommer", model.status)
        model.selectedSceneID = first
        await model.openInEditor(first)
        await model.quiet.finish()
    }

    private func commit(_ ref: String, at url: URL) throws -> String? { try GitRepository.open(url).resolve(ref)?.hex }
    private var snapshotRef: String { Snapshots.ref(device: DeviceID.current) }
    private var contacts: Int { model.log.filter { $0.hasPrefix("Von selbst abgeglichen") }.count }
    private var isDone: Bool { if case .done = model.serverState { true } else { false } }

    func testOpeningBringsInWhatIsNew() async throws {
        try await elsewhere("Lene kam an. Es regnete.\n")
        try await open()
        XCTAssertTrue(isDone, "\(model.serverState)")
        XCTAssertEqual(model.scene(first)?.body, "Lene kam an. Es regnete.\n")
        let shown = try await model.editor.text()
        XCTAssertEqual(shown, "Lene kam an. Es regnete.\n", "in the editor too")
        XCTAssertEqual(model.totalWords, 5)
        XCTAssertFalse(model.busy || model.changingFiles)
        XCTAssertEqual(try commit("HEAD", at: here), try commit("refs/heads/main", at: server))

        // Back in the app, with the book open all the while.
        try await elsewhere("Lene kam an. Es regnete. Sie blieb.\n")
        model.isAway = true
        model.cameBack()
        await model.quiet.finish()
        XCTAssertEqual(model.scene(first)?.body, "Lene kam an. Es regnete.\n", "looked a moment ago")
        model.serverState = .unreachable("")
        model.networkChanged()
        await model.quiet.finish()
        XCTAssertEqual(model.scene(first)?.body, "Lene kam an. Es regnete. Sie blieb.\n")
        XCTAssertTrue(isDone)
    }

    /// What isn't in a version yet stays as it is, and nothing is saved or merged unasked.
    func testUnsavedTextWaits() async throws {
        try await elsewhere("Lene kam an. Es regnete.\n")
        let book = try MobileBook(url: here), second = try book.addScene(toChapter: book.manifest.chapters[0].id, after: first).id
        try write("Noch nicht gesichert.\n", to: second, of: book)
        let head = try commit("HEAD", at: here)
        try await open()
        XCTAssertEqual(model.serverState, .hasNew)
        XCTAssertNotNil(model.serverTaskNote)
        XCTAssertEqual(try commit("HEAD", at: here), head)
        XCTAssertEqual(model.scene(first)?.body, "Lene kam an.\n")
        XCTAssertEqual(model.scene(second)?.body, "Noch nicht gesichert.\n")

        await model.sync()
        XCTAssertTrue(isDone, "\(model.serverState) \(model.status)")
        XCTAssertEqual(model.scene(first)?.body, "Lene kam an. Es regnete.\n")
        XCTAssertEqual(model.scene(second)?.body, "Noch nicht gesichert.\n")
        XCTAssertEqual(try commit("HEAD", at: here), try commit("refs/heads/main", at: server))
    }

    func testBothSidesWentOn() async throws {
        try await elsewhere("Lene kam an. Es regnete.\n")
        let book = try MobileBook(url: here)
        try write("Lene kam an. Es schneite.\n", to: first, of: book)
        let ours = try XCTUnwrap(book.saveVersion(author: author)).commit, theirs = try commit("refs/heads/main", at: server)
        try await open()
        XCTAssertEqual(model.serverState, .needsMerge)
        XCTAssertNil(model.openMerge, "no question unasked")
        XCTAssertEqual(try commit("HEAD", at: here), ours)
        XCTAssertEqual(try commit("refs/heads/main", at: server), theirs)

        await model.sync()
        XCTAssertNotNil(model.openMerge)
        model.sendByItself()
        await model.quiet.finish()
        model.postponeMerge()
        XCTAssertEqual(model.serverState, .needsMerge, "still to do")
        XCTAssertFalse(model.isProblem, "the message goes away: on iPhone it covers the line that reminds")
    }

    func testSavingAndClosingSend() async throws {
        try await open()
        _ = try await model.replaceInEditor(first, with: "Lene kam spät an.\n")
        await model.saveVersion()
        await model.quiet.finish()
        XCTAssertEqual(try commit("refs/heads/main", at: server), try commit("HEAD", at: here))
        XCTAssertTrue(isDone)

        // Nothing new: the server isn't asked again.
        let asked = contacts
        model.sendByItself()
        await model.quiet.finish()
        XCTAssertEqual(contacts, asked)

        // Typed and not saved: no version of it, but the snapshot goes along.
        let version = try commit("HEAD", at: here)
        _ = try await model.replaceInEditor(first, with: "Lene kam sehr spät an.\n")
        await model.closeBook()
        XCTAssertEqual(model.serverState, .unknown)
        await model.quiet.finish()
        XCTAssertEqual(try commit("HEAD", at: here), version)
        XCTAssertEqual(try commit("refs/heads/main", at: server), version)
        let snapshot = try commit(snapshotRef, at: here)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(try commit(snapshotRef, at: server), snapshot)
    }

    /// The writer goes on while the server's versions come in: saves, closes the book, opens it
    /// again. Whichever comes first, nothing is lost and the book stays whole.
    func testTheWritersActionsInBetween() async throws {
        for round in 0..<12 {
            try await elsewhere("Lene kam an. Runde \(round).\n")
            await model.openBook(here)
            model.selectedSceneID = first
            try await Task.sleep(for: .milliseconds(15 * round))
            switch round % 3 {
            case 0: await model.saveVersion()
            case 1: await model.closeBook()
            default:
                await model.startExperiment(named: "Versuch \(round)", carryChanges: true)
                await model.switchTo("main")
            }
            XCTAssertFalse(model.isProblem, model.status)
            if round % 3 == 1 {
                await model.quiet.finish()
                XCTAssertNil(model.bookTitle, "closed stays closed")
                await model.openBook(here)
            }
            await model.quiet.finish()
            // Come in by now, or left to "Abgleichen"; never half.
            if model.serverState == .hasNew { await model.sync() }
            XCTAssertTrue(isDone, "\(round): \(model.serverState) \(model.status)")
            XCTAssertEqual(model.scene(first)?.body, "Lene kam an. Runde \(round).\n")
            let unsaved = await model.hasUnsavedChanges()
            XCTAssertFalse(unsaved, "\(round): the files are the version's")
            XCTAssertEqual(try commit("refs/heads/main", at: here), try commit("refs/heads/main", at: server))
            await model.closeBook()
            await model.quiet.finish()
        }
    }

    func testMilestonesAndExperimentsAreSent() async throws {
        try await open()
        await model.setMilestone(name: "Erste Fassung", note: "")
        await model.quiet.finish()
        XCTAssertNotNil(try commit("refs/tags/milestone/Erste-Fassung", at: server))
        await model.startExperiment(named: "Umbau", carryChanges: false)
        await model.quiet.finish()
        XCTAssertNotNil(try commit("refs/heads/experiments/Umbau", at: server))
        await model.shelve(try XCTUnwrap(model.currentExperiment))
        await model.quiet.finish()
        XCTAssertNil(try commit("refs/heads/experiments/Umbau", at: server))
        XCTAssertNotNil(try commit("refs/heads/shelved/Umbau", at: server))
    }

    /// Another device's experiment comes along even while something here isn't saved.
    func testExperimentsComeInBesideUnsavedText() async throws {
        try await elsewhere("Lene kam an.\n")
        let there = try MobileBook(url: folder.appendingPathComponent("Dort.crea"))
        try await there.versions(author: author).startExperiment(named: "Anders", carryChanges: false) {}
        _ = try await there.sync(author: author, credentials: none, device: "dort")
        try write("Lene kam nie an.\n", to: first, of: try MobileBook(url: here))
        try await open()
        XCTAssertEqual(model.experiments.map(\.name), ["Anders"])
        XCTAssertEqual(model.scene(first)?.body, "Lene kam nie an.\n")
        XCTAssertTrue(isDone, "\(model.serverState)")
    }

    /// A book may come from someone else, and name a server of theirs.
    func testAnUnknownServerIsAskedAboutFirst() async throws {
        ServerTrust.store = MemoryServerTrust()
        try write("Geheim.\n", to: first, of: try MobileBook(url: here))
        let theirs = try commit("refs/heads/main", at: server)
        try await open()
        XCTAssertEqual(model.serverState, .untrusted)
        await model.saveVersion()
        await model.quiet.finish()
        await model.sync()
        XCTAssertEqual(model.unknownServer, server.path)
        XCTAssertEqual(try commit("refs/heads/main", at: server), theirs, "nothing went there")
        XCTAssertNil(try commit(snapshotRef, at: server))

        await model.trustServer()
        XCTAssertNil(model.unknownServer)
        XCTAssertTrue(isDone, "\(model.serverState) \(model.status)")
        XCTAssertEqual(try commit("refs/heads/main", at: server), try commit("HEAD", at: here))
    }

    /// Another address for sending counts too.
    func testASecondAddressForSendingIsAskedAbout() async throws {
        let config = here.appendingPathComponent(".git/config")
        let text = try String(contentsOf: config, encoding: .utf8)
        try text.replacingOccurrences(of: "\turl = \(server.path)", with: "\turl = \(server.path)\n\tpushurl = /anderswo/buch.git").write(to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(try MobileBook(url: here).serverAddresses, [server.path, "/anderswo/buch.git"])
        try await open()
        XCTAssertEqual(model.serverState, .untrusted)
    }

    func testSwitchedOff() async throws {
        try await elsewhere("Lene kam an. Es regnete.\n")
        model.syncsByItself = false
        try await open()
        XCTAssertEqual(model.serverState, .unknown)
        XCTAssertEqual(model.scene(first)?.body, "Lene kam an.\n")
        XCTAssertEqual(contacts, 0)
    }

    /// Nothing listens there: said beside the words, not as a message.
    func testAServerThatIsntThere() async throws {
        let address = "http://127.0.0.1:9/buch.git"
        try GitRepository.open(here).setServerAddress(address)
        ServerTrust.store.trust(address)
        try await open()
        guard case .unreachable = model.serverState else { return XCTFail("\(model.serverState)") }
        XCTAssertEqual(model.serverNote, "Server nicht erreichbar")
        XCTAssertFalse(model.isProblem, model.status)
    }

    /// The server takes the connection and then says nothing: writing and saving go on meanwhile,
    /// and neither the writer's own sync nor the book's deletion waits for ever.
    func testAServerThatDoesntAnswerHoldsNothingUp() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        var place = sockaddr_in()
        place.sin_family = sa_family_t(AF_INET)
        place.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port: UInt16 = withUnsafeMutablePointer(to: &place) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                XCTAssertEqual(bind(listener, $0, size), 0)
                XCTAssertEqual(listen(listener, 5), 0)
                getsockname(listener, $0, &size)
            }
            return UInt16(bigEndian: $0.pointee.sin_port)
        }
        let address = "http://127.0.0.1:\(port)/buch.git"
        try GitRepository.open(here).setServerAddress(address)
        ServerTrust.store.trust(address)
        LibGit2.setTimeouts(connecting: 3, waiting: 3)

        await model.openBook(here)
        model.selectedSceneID = first
        await model.openInEditor(first)
        XCTAssertEqual(model.serverState, .syncing)
        let start = Date()
        _ = try await model.replaceInEditor(first, with: "Lene schrieb weiter.\n")
        await model.saveVersion()
        XCTAssertTrue(model.status.hasPrefix("Gesichert"), model.status)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "not held up by the server")
        XCTAssertEqual(model.serverState, .syncing)
        await model.quiet.finish()
        guard case .unreachable = model.serverState else { return XCTFail("\(model.serverState)") }

        // On its way out when the writer asks for it: ended, then tried anew.
        model.networkChanged()
        try await Task.sleep(for: .milliseconds(200))
        await model.sync()
        XCTAssertTrue(model.isProblem)
        guard case .unreachable = model.serverState else { return XCTFail("\(model.serverState)") }
    }
}
