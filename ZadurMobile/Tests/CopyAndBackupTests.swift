import XCTest
@testable import ZadurMobile
import ZadurKit

/// "Sichern unter …" and backups on the device, with libgit2 and Zadur's own ZIP code. That the
/// Mac reads these backups, and the iPad the Mac's, ZadurCore's ZipArchiveTests check.
final class CopyAndBackupTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.temporaryDirectory.appendingPathComponent("kopien-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: folder) }

    private func write(_ book: MobileBook, _ text: String) throws {
        var scene = try book.readScene(book.manifest.sceneIDs[0])
        scene.body = text
        try book.writeScene(scene)
    }

    private func text(_ book: MobileBook) throws -> String { try book.readScene(book.manifest.sceneIDs[0]).body }

    /// Two versions, an experiment, a milestone, a snapshot, something not saved, and what
    /// belongs to this device only.
    private func newBook() async throws -> MobileBook {
        let book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Ein Sommer am See", author: author)
        try write(book, "Am Steg lag ein Boot.\n")
        _ = try book.saveVersion(author: author)
        let versions = book.versions(author: author)
        _ = try await versions.startExperiment(named: "Maras Sicht", carryChanges: false) {}
        try write(book, "Mara sah ein Boot.\n")
        try await versions.switchTo("main") { _ = try book.saveVersion(author: self.author) }
        try book.reload()
        try await versions.setMilestone(name: "Erste Fassung", fallbackName: "Zadur") {}
        try write(book, "Noch nicht gesichert.\n")
        _ = try await MobileBook.snapshot(of: book.url, author: author)
        try fm.createDirectory(at: book.url.appendingPathComponent(".local"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: book.url.appendingPathComponent(".local/state.json"))
        return book
    }

    private func refs(_ book: MobileBook) -> [String: String] {
        Dictionary(uniqueKeysWithValues: book.repository.references(matching: "refs/*").compactMap { name in
            book.repository.resolve(name).map { (name, $0.hex) }
        })
    }

    /// What's in the folder, unfinished copies included.
    private func files() throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: folder.path)) }

    // MARK: Sichern unter

    func testACopyHasEverythingAndTheOriginalStays() async throws {
        let book = try await newBook(), before = refs(book)
        XCTAssertNil(book.repository.integrityProblem())
        let place = folder.appendingPathComponent("Sommer Kopie.crea")
        try MobileBook.copy(book.url, to: place, keepServer: true)
        let copy = try MobileBook(url: place)
        XCTAssertEqual(refs(copy), before)
        XCTAssertTrue(before.keys.contains { $0.hasPrefix("refs/crea/snapshots/") }, "\(before.keys)")
        XCTAssertTrue(before.keys.contains("refs/heads/experiments/Maras-Sicht"), "\(before.keys)")
        XCTAssertEqual(try text(copy), "Noch nicht gesichert.\n")
        XCTAssertTrue(fm.fileExists(atPath: place.appendingPathComponent(".local/state.json").path))

        try write(copy, "Nur in der Kopie.\n")
        _ = try copy.saveVersion(author: author)
        XCTAssertEqual(refs(book), before)
        XCTAssertEqual(try text(book), "Noch nicht gesichert.\n")
        XCTAssertEqual(try files(), ["Sommer.crea", "Sommer Kopie.crea"])
    }

    func testTheServerStaysOrIsForgotten() async throws {
        let book = try await newBook(), server = folder.appendingPathComponent("server.git")
        _ = try GitRepository.create(at: server, bare: true)
        try book.connect(to: server.path, author: author, credentials: GitCredentials())
        let connected = folder.appendingPathComponent("Verbunden.crea"), alone = folder.appendingPathComponent("Allein.crea")
        try MobileBook.copy(book.url, to: connected, keepServer: true)
        try MobileBook.copy(book.url, to: alone, keepServer: false)
        XCTAssertEqual(try MobileBook(url: connected).server, server.path)
        XCTAssertEqual(book.server, server.path)

        // The independent copy can get a server of its own, with all versions.
        let copy = try MobileBook(url: alone), other = folder.appendingPathComponent("anderer.git")
        XCTAssertNil(copy.server)
        XCTAssertTrue(copy.repository.references(matching: "refs/remotes/*").isEmpty)
        _ = try GitRepository.create(at: other, bare: true)
        try copy.connect(to: other.path, author: author, credentials: GitCredentials())
        XCTAssertEqual(try GitRepository.open(other).resolve("refs/heads/main")?.hex, copy.repository.headCommit)
    }

    func testADamagedBookIsntCopiedAsIfItWereWhole() async throws {
        let book = try await newBook()
        // A file only an older version has.
        let old = try XCTUnwrap(book.repository.find("main:scenes/\(book.manifest.sceneIDs[0]).md")).hex
        let object = book.url.appendingPathComponent(".git/objects/\(old.prefix(2))/\(old.dropFirst(2))")
        XCTAssertTrue(fm.fileExists(atPath: object.path))
        try fm.removeItem(at: object)
        XCTAssertNotNil(try GitRepository.open(book.url).integrityProblem())
        XCTAssertThrowsError(try MobileBook.copy(book.url, to: folder.appendingPathComponent("Kopie.crea"), keepServer: true)) {
            guard case CopyError.damaged(let problem) = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(problem.contains(old), problem)
        }
        XCTAssertEqual(try files(), ["Sommer.crea"], "nothing half done is left")
    }

    func testNoCopyWhileGitWritesOrIntoItself() async throws {
        let book = try await newBook()
        XCTAssertThrowsError(try MobileBook.copy(book.url, to: book.url.appendingPathComponent("scenes/Kopie.crea"), keepServer: true)) {
            XCTAssertEqual($0 as? CopyError, .insideItself)
        }
        try Data().write(to: book.url.appendingPathComponent(".git/index.lock"))
        XCTAssertThrowsError(try MobileBook.copy(book.url, to: folder.appendingPathComponent("Kopie.crea"), keepServer: true)) {
            XCTAssertEqual($0 as? CopyError, .busy)
        }
        XCTAssertEqual(try files(), ["Sommer.crea"])
    }

    @MainActor func testNamesWithDotsStayWhole() throws {
        XCTAssertEqual(AppModel.freeLocation(for: "Fassung 2.1.crea", in: folder).lastPathComponent, "Fassung 2.1.crea")
        try fm.createDirectory(at: folder.appendingPathComponent("Fassung 2.1.crea"), withIntermediateDirectories: true)
        XCTAssertEqual(AppModel.freeLocation(for: "Fassung 2.1.crea", in: folder).lastPathComponent, "Fassung 2.1 2.crea")
        XCTAssertEqual(AppModel.freeLocation(for: "buch.crea", in: folder).lastPathComponent, "buch.crea")
    }

    // MARK: Backups

    func testBackupRotateAndRestore() async throws {
        let book = try await newBook(), backups = folder.appendingPathComponent("Backups"), shelf = folder.appendingPathComponent("Regal")
        XCTAssertThrowsError(try BookBackup.make(of: book.url, title: book.title, in: backups, keep: 2)) {
            guard case Backup.BackupError.folderUnavailable = $0 else { return XCTFail("\($0)") }
        }
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        let start = Date(timeIntervalSince1970: 1_795_000_000)
        let made = try (0..<3).map { try BookBackup.make(of: book.url, title: book.title, in: backups, keep: 2, date: start + Double($0) * 86_400) }
        XCTAssertTrue(made[0].lastPathComponent.hasPrefix("Ein Sommer am See (Sommer) – Backup 20"), made[0].lastPathComponent)
        XCTAssertEqual(Backup.list(in: backups, title: book.title, book: book.url).map(\.url.lastPathComponent), made.dropFirst().reversed().map(\.lastPathComponent))

        let restored = try MobileBook(url: BookBackup.restore(made[2], into: shelf))
        XCTAssertEqual(restored.url.lastPathComponent, "Sommer.crea")
        XCTAssertEqual(refs(restored), refs(book))
        XCTAssertNil(restored.repository.integrityProblem())
        XCTAssertEqual(try text(restored), "Noch nicht gesichert.\n")
        XCTAssertFalse(fm.fileExists(atPath: restored.url.appendingPathComponent(".local").path), "what's only for this device stays here")
        // Only what wasn't saved counts as changed, and one can go on writing.
        XCTAssertEqual(try restored.repository.changedPaths(), try book.repository.changedPaths())
        XCTAssertNotNil(try restored.saveVersion(author: author))
        XCTAssertEqual(try BookBackup.restore(made[2], into: shelf).lastPathComponent, "Sommer (wiederhergestellt).crea", "the first stays")
    }

    func testDamagedBackupsAndFormerNames() async throws {
        let book = try await newBook(), shelf = folder.appendingPathComponent("Regal")
        let zip = try BookBackup.make(of: book.url, title: book.title, in: folder, keep: 5)
        var bytes = try Data(contentsOf: zip)
        // In git's newest object: the history would have a hole.
        let head = try XCTUnwrap(book.repository.headCommit)
        let name = try XCTUnwrap(bytes.range(of: Data(".git/objects/\(head.prefix(2))/\(head.dropFirst(2))".utf8)))
        bytes[name.upperBound + 20] ^= 0x55
        let broken = folder.appendingPathComponent("kaputt.crea.zip")
        try bytes.write(to: broken)
        XCTAssertThrowsError(try BookBackup.restore(broken, into: shelf))
        XCTAssertEqual((try? fm.contentsOfDirectory(atPath: shelf.path)) ?? [], [])

        // From when Zadur was called Stet: the shelf shows .crea books.
        let old = folder.appendingPathComponent("Alt.stet")
        try fm.copyItem(at: book.url, to: old)
        let packed = try Backup.pack(old)
        defer { try? fm.removeItem(at: packed.deletingLastPathComponent()) }
        XCTAssertEqual(try BookBackup.restore(packed, into: shelf).lastPathComponent, "Alt.crea")
    }

    func testAChosenFolderIsRemembered() throws {
        let chosen = folder.appendingPathComponent("Wolke")
        try fm.createDirectory(at: chosen, withIntermediateDirectories: true)
        let access = try BackupFolder(chosen: chosen).open()
        XCTAssertEqual(access.url.resolvingSymlinksInPath().path, chosen.resolvingSymlinksInPath().path)
        XCTAssertEqual(try BackupFolder().open().url.lastPathComponent, "Backups")
    }
}
