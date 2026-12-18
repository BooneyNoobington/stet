import CryptoKit
import XCTest
@testable import ZadurMobile
@testable import ZadurKit

/// Signatures, timestamps and proofs on the device (the Mac's ProofTests), with throwaway keys in
/// memory and a timestamp service inside the tests.
final class ProofTests: XCTestCase {
    private let author = Author(name: "Lene Test", email: "lene@example.com")!
    private let services = [TimestampAuthority(name: "Dienst A", url: "http://a.test"), TimestampAuthority(name: "Dienst B", url: "http://b.test")]
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("nachweise-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        DeviceSigning.current = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func signer(_ device: String = "iPad") -> SSHSigner {
        SSHSigner(Curve25519.Signing.PrivateKey(), comment: "Zadur – Signatur – \(device)")
    }

    private func newBook(_ name: String = "Sommer") throws -> MobileBook {
        try MobileBook.create(at: folder.appendingPathComponent("\(name).crea"), title: "Ein Sommer am See", author: author)
    }

    private func write(_ book: MobileBook, _ text: String) throws {
        var scene = try book.readScene(book.manifest.sceneIDs[0])
        scene.body = text
        try book.writeScene(scene)
    }

    private func state(_ book: MobileBook, _ revision: String = "HEAD") async -> SignatureInfo.State? {
        await book.signatures(of: [revision])[revision]?.state
    }

    // MARK: Signing

    func testVersionsAreSignedSnapshotsAreNot() async throws {
        DeviceSigning.current = signer()
        let book = try newBook()
        let first = try XCTUnwrap(book.repository.headCommit)
        var found = await state(book)
        XCTAssertEqual(found, .good, "the first version is signed")
        XCTAssertEqual(BookSigners(inBook: book.url).all().map(\.label), ["Zadur – Signatur – iPad"])
        XCTAssertEqual(try book.repository.changedPaths(), [], "the key is part of the first version")

        try write(book, "Am Steg lag ein Boot.\n")
        let snapshot = try await MobileBook.snapshot(of: book.url, device: "test01", author: author)
        found = await state(book, try XCTUnwrap(snapshot))
        XCTAssertEqual(found, .unsigned)

        let saved = try XCTUnwrap(book.saveVersion(author: author))
        found = await state(book)
        XCTAssertEqual(found, .good)
        XCTAssertEqual(book.repository.headCommit, saved.commit)
        XCTAssertEqual(book.repository.currentBranch, "main")
        let log = try book.repository.log(limit: 5)
        XCTAssertEqual(log.map(\.hash), [saved.commit, first])
        XCTAssertEqual(log[0].parents, [first])
        XCTAssertEqual(log[0].author, author.name)
        XCTAssertFalse(log[0].message.contains("SIGNATURE"))
    }

    func testWithoutASignatureEverythingIsAsBefore() async throws {
        let book = try newBook()
        try write(book, "Am Steg lag ein Boot.\n")
        XCTAssertNotNil(try book.saveVersion(author: author))
        let found = await state(book)
        XCTAssertEqual(found, .unsigned)
        XCTAssertTrue(BookSigners(inBook: book.url).all().isEmpty)
    }

    /// The key goes into an existing book together with the first version it signs, not before:
    /// opening a book changes nothing in it.
    func testTheKeyComesWithTheFirstSignedVersion() async throws {
        let book = try newBook()
        DeviceSigning.current = signer()
        XCTAssertNil(try book.saveVersion(author: author), "nothing new, no version")
        try write(book, "Am Steg lag ein Boot.\n")
        let saved = try XCTUnwrap(book.saveVersion(author: author))
        XCTAssertTrue(saved.subject.contains("Signatur-Schlüssel"), saved.subject)
        XCTAssertEqual(try book.repository.changedPaths(), [])
    }

    func testKeysOfOtherDevicesAndChangedVersions() async throws {
        DeviceSigning.current = signer("iPhone")
        let book = try newBook()
        DeviceSigning.current = signer()
        var found = await state(book)
        XCTAssertEqual(found, .good, "known through signers/")
        try FileManager.default.removeItem(at: book.url.appendingPathComponent(BookSigners.folder))
        found = await state(book)
        XCTAssertEqual(found, .unknownKey)

        let head = try XCTUnwrap(book.repository.resolve("HEAD"))
        let parts = try XCTUnwrap(book.repository.signature(of: head))
        let changed = Data(String(decoding: parts.payload, as: UTF8.self).replacingOccurrences(of: "Lene", with: "Lena").utf8)
        XCTAssertEqual(SignatureInfo(armored: parts.signature, payload: changed, knownKeys: [], date: Date()).state, .bad)
    }

    func testMergesAndMilestonesAreSigned() async throws {
        DeviceSigning.current = signer()
        let server = folder.appendingPathComponent("server.git")
        _ = try GitRepository.create(at: server, bare: true)
        let a = try newBook("A")
        try write(a, "Eins.\n\nZwei.\n\nDrei.\n")
        _ = try a.saveVersion(author: author)
        try a.connect(to: server.path, author: author, credentials: GitCredentials())
        let place = folder.appendingPathComponent("B.crea")
        _ = try GitRepository.clone(from: server.path, to: place, context: RemoteContext(credentials: GitCredentials()))
        let b = try MobileBook(url: place)
        try write(a, "Eins von A.\n\nZwei.\n\nDrei.\n")
        _ = try await a.sync(author: author, credentials: GitCredentials())
        try write(b, "Eins.\n\nZwei.\n\nDrei von B.\n")
        let result = try await b.sync(author: author, credentials: GitCredentials())
        guard case .merged(let commit) = result.integration else { return XCTFail("\(result.integration)") }
        let found = await state(b, commit)
        XCTAssertEqual(found, .good)
        XCTAssertEqual(try b.repository.log(limit: 1).first?.parents.count, 2)

        let milestone = try await b.versions(author: author).setMilestone(name: "An den Club", note: "Für Mai", fallbackName: "Zadur", save: {})
        let tag = try XCTUnwrap(milestone)
        XCTAssertEqual(tag.commit, commit)
        let tags = b.repository.tags(under: "milestone/")
        XCTAssertEqual(tags.map(\.subject), ["An den Club"])
        XCTAssertFalse(tags[0].message.contains("SIGNATURE"))
    }

    // MARK: This device's settings

    /// The other tests count on unsigned versions, also where the simulator's app signs.
    @MainActor
    func testTheAppSignsNothingInTests() {
        XCTAssertFalse(ProofSettings.stored === UserDefaults.standard)
        XCTAssertFalse(ProofSettings().signs)
        XCTAssertFalse(ProofSettings().timestampsOn)
    }

    private final class MemoryKeys: SigningKeyStore {
        var key: Data?
        var isLocked = false
        func load() throws -> Data? {
            if isLocked { throw CocoaError(.fileReadNoPermission) }
            return key
        }
        func save(_ key: Data) throws { self.key = key }
    }

    @MainActor
    func testTheKeyStaysTheSame() throws {
        let name = "zadur-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = MemoryKeys()
        let settings = ProofSettings(defaults: defaults, keys: keys)
        XCTAssertFalse(settings.signs)
        XCTAssertNil(keys.key, "no key before it's wanted")
        settings.setSigns(true)
        let key = try XCTUnwrap(settings.publicKey)
        XCTAssertEqual(DeviceSigning.current?.publicKey, key)
        settings.setSigns(false)
        XCTAssertNil(DeviceSigning.current)
        XCTAssertNotNil(keys.key)

        settings.setSigns(true)
        XCTAssertEqual(ProofSettings(defaults: defaults, keys: keys).publicKey, key, "the next time the app runs")

        // The keychain can't be read: versions go unsigned, the setting stays and the app says why.
        keys.isLocked = true
        let locked = ProofSettings(defaults: defaults, keys: keys)
        XCTAssertTrue(locked.signs)
        XCTAssertNotNil(locked.problem)
        XCTAssertNil(DeviceSigning.current)
        keys.isLocked = false
        locked.prepare()
        XCTAssertNil(locked.problem)
        XCTAssertEqual(DeviceSigning.current?.publicKey, key)
    }

    // MARK: Timestamps

    func testStampsAndTheProofOfAVersion() async throws {
        DeviceSigning.current = signer()
        let tsa = try TestTSA()
        let book = try newBook()
        try write(book, "Am Steg lag ein Boot.\n")
        _ = try book.saveVersion(author: author)
        let head = try XCTUnwrap(book.repository.headCommit)
        let stampBook = book.stamps(author: author)

        let offline = TimestampClient(transport: { _, _ in throw URLError(.notConnectedToInternet) })
        var queued = try await stampBook.queueVersion(daily: true)
        XCTAssertTrue(queued)
        queued = try await stampBook.queueVersion(daily: true)
        XCTAssertFalse(queued, "one a day")
        var run = await stampBook.process(authorities: services, client: offline)
        XCTAssertEqual(run.pending, 1)
        run = await stampBook.process(authorities: services, client: tsa.client)
        XCTAssertEqual(run.stamped, 2)
        XCTAssertEqual(run.pending, 0)
        XCTAssertEqual(tsa.requests, 2)
        XCTAssertEqual(try book.repository.changedPaths(), [], "stamps aren't changes to the book")

        let stamps = await stampBook.all()[head] ?? []
        XCTAssertEqual(stamps.map(\.authority).sorted(), ["Dienst A", "Dienst B"])
        let receipt = try await stampBook.receipt(for: "HEAD")
        for stamp in stamps {
            XCTAssertEqual(stamp.digest, receipt.digest)
            let checked = try XCTUnwrap(stamp.verify(anchors: [tsa.caCertificate]))
            XCTAssertTrue(checked.trusted, checked.trustProblem ?? "")
            XCTAssertEqual(checked.signer, "Zadur Test TSA")
            XCTAssertEqual(stamp.verify()?.trusted, false, "iOS doesn't know this authority")
        }

        let place = folder.appendingPathComponent("Nachweis")
        let signer = try XCTUnwrap(DeviceSigning.current)
        _ = try await Proof.writeVersion(head, of: Proof.Source(title: book.title, authors: book.manifest.authors, stamps: stampBook), stamps: stamps,
                                         signing: Proof.Signer(label: "Probe") {
                                             DetachedSignature(sshSignature: Data(try signer.sign(Data(contentsOf: $0), namespace: DetachedSignature.namespace).utf8),
                                                               of: $0.lastPathComponent, by: signer.publicKey)
                                         },
                                         versionSignature: nil, to: place, anchors: [tsa.caCertificate])
        for name in ["LIESMICH.txt", "Beleg.txt", "Beleg.txt.sig", "Schlüssel.allowed_signers", "Zeitstempel – Dienst A.tsr", "Zertifikate-Dienst-B.pem"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: place.appendingPathComponent(name).path), name)
        }
        for path in receipt.paths {
            let data = try Data(contentsOf: place.appendingPathComponent("Buch").appendingPathComponent(path))
            XCTAssertTrue(receipt.text.contains("\(data.sha256.hex)  \(path)\n"), path)
        }
        let signature = try XCTUnwrap(SSHSignature(armored: String(contentsOf: place.appendingPathComponent("Beleg.txt.sig"), encoding: .utf8)))
        XCTAssertEqual(signature.verify(receipt.data, namespace: DetachedSignature.namespace), true)
    }

    func testAStampedFileIsRecognised() async throws {
        let tsa = try TestTSA()
        let book = try newBook()
        let file = folder.appendingPathComponent("Roman.pdf")
        try Data("%PDF-Probe".utf8).write(to: file)
        let stampBook = book.stamps(author: author)
        try await stampBook.queueFile(file)
        _ = await stampBook.process(authorities: services, client: tsa.client)
        let renamed = folder.appendingPathComponent("Roman (2).pdf")
        try FileManager.default.copyItem(at: file, to: renamed)
        let known = try await stampBook.check(file: renamed, anchors: [tsa.caCertificate])
        XCTAssertEqual(known.stamps.count, 2)
        XCTAssertTrue(known.text.contains("(damals „Roman.pdf“)"), known.text)
        try Data("%PDF-Anders".utf8).write(to: renamed)
        let other = try await stampBook.check(file: renamed, anchors: [tsa.caCertificate])
        XCTAssertTrue(other.stamps.isEmpty)
    }

    /// Stamps reach the other devices, also where both stamped the same version (git's
    /// cat_sort_uniq), and what's there already isn't sent again.
    func testStampsTravelThroughTheServer() async throws {
        let tsa = try TestTSA(), none = GitCredentials()
        let server = folder.appendingPathComponent("server.git")
        _ = try GitRepository.create(at: server, bare: true)
        let a = try newBook("A")
        let head = try XCTUnwrap(a.repository.headCommit)
        func stamp(_ book: MobileBook, _ service: Int) async throws {
            try await book.stamps(author: author).queueVersion(head)
            let run = await book.stamps(author: author).process(authorities: [services[service]], client: tsa.client)
            XCTAssertEqual(run.stamped, 1)
        }
        func names(_ book: MobileBook) async -> [String] { (await book.stamps().all()[head] ?? []).map(\.authority).sorted() }

        // Stamped before there was a server, and sent along with the book.
        try await stamp(a, 0)
        try a.connect(to: server.path, author: author, credentials: none)
        let place = folder.appendingPathComponent("B.crea")
        _ = try GitRepository.clone(from: server.path, to: place, context: RemoteContext(credentials: none))
        let b = try MobileBook(url: place)
        try await b.fetchNotes(credentials: none)
        var found = await names(b)
        XCTAssertEqual(found, ["Dienst A"])

        // Both stamp the same version before they meet.
        try await stamp(b, 1)
        try await a.stamps(author: author).queueVersion(head)
        _ = await a.stamps(author: author).process(authorities: [TimestampAuthority(name: "Dienst C", url: "http://c.test")], client: tsa.client)
        var result = try await b.sync(author: author, credentials: none)
        XCTAssertTrue(result.pushed)
        result = try await a.sync(author: author, credentials: none)
        XCTAssertTrue(result.pushed)
        found = await names(a)
        XCTAssertEqual(found, ["Dienst A", "Dienst B", "Dienst C"])
        _ = try await b.sync(author: author, credentials: none)
        found = await names(b)
        XCTAssertEqual(found, ["Dienst A", "Dienst B", "Dienst C"])
        result = try await b.sync(author: author, credentials: none)
        XCTAssertFalse(result.pushed, "nothing new to send")
        XCTAssertEqual(a.repository.resolve(BookStamps.notesRef)?.hex, b.repository.resolve(BookStamps.notesRef)?.hex)
    }

    // MARK: With the Mac (scripts/test-mobile-signing.sh)

    /// A book the Mac signed and stamped: the device reads all of it as the Mac does, then goes
    /// on writing, signing and stamping. The Mac's tools check that afterwards.
    func testABookFromTheMac() async throws {
        guard let path = ProcessInfo.processInfo.environment["ZADUR_SIGNED_BOOK"] else {
            throw XCTSkip("run scripts/test-mobile-signing.sh")
        }
        let place = URL(fileURLWithPath: path)
        let ca = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(contentsOf: place.appendingPathComponent("mac-ca.der")) as CFData))
        let receipts = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: place.appendingPathComponent("receipts.json")))
        let book = try MobileBook(url: place.appendingPathComponent("Buch.crea"))
        let stampBook = book.stamps(author: author)

        let versions = try book.repository.log(limit: 100)
        XCTAssertEqual(Set(versions.map(\.hash)), Set(receipts.keys))
        let signatures = await book.signatures(of: versions.map(\.hash))
        XCTAssertEqual(versions.filter { signatures[$0.hash]?.state == .good }.count, versions.count)
        for (commit, digest) in receipts {
            let receipt = try await stampBook.receipt(for: commit)
            XCTAssertEqual(receipt.digest.hex, digest)
        }
        let stamps = await stampBook.all().values.flatMap { $0 }
        XCTAssertFalse(stamps.isEmpty)
        for stamp in stamps { XCTAssertEqual(stamp.verify(anchors: [ca])?.trusted, true) }

        DeviceSigning.current = signer()
        let tsa = try TestTSA()
        try write(book, "Auf dem iPad weitergeschrieben: „Schöne Grüße“.\n")
        let saved = try XCTUnwrap(book.saveVersion(author: author))
        _ = try await book.versions(author: author).setMilestone(name: "Vom iPad", note: "Zeile eins\n# kein Kommentar", fallbackName: "Zadur", save: {})
        try await stampBook.queueVersion()
        for commit in receipts.keys { try await stampBook.queueVersion(commit) }  // onto the Mac's own notes
        let run = await stampBook.process(authorities: services, client: tsa.client)
        XCTAssertEqual(run.stamped, 2 * (receipts.count + 1))
        try (SecCertificateCopyData(tsa.caCertificate) as Data).write(to: place.appendingPathComponent("ipad-ca.der"))
        let signer = try XCTUnwrap(DeviceSigning.current)
        _ = try await Proof.writeVersion(saved.commit, of: Proof.Source(title: book.title, authors: book.manifest.authors, stamps: stampBook),
                                         stamps: stampBook.all()[saved.commit] ?? [], signing: Proof.Signer(label: "iPad") {
                                             DetachedSignature(sshSignature: Data(try signer.sign(Data(contentsOf: $0), namespace: DetachedSignature.namespace).utf8),
                                                               of: $0.lastPathComponent, by: signer.publicKey)
                                         },
                                         versionSignature: nil, to: place.appendingPathComponent("Nachweis"), anchors: [tsa.caCertificate])
    }
}
