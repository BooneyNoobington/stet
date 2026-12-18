import CryptoKit
import Foundation
import Observation
import ZadurKit

/// This device's signing and timestamp settings, for all books (the Mac's `ProofSettings`).
@MainActor @Observable
final class ProofSettings {
    /// Whether the writer wants versions signed on this device.
    private(set) var signs: Bool
    /// This device's public key, while it signs.
    private(set) var publicKey: SSHPublicKey?
    /// Why versions can't be signed although they should be.
    private(set) var problem: String?
    var timestampsOn: Bool { didSet { defaults.set(timestampsOn, forKey: "timestamps") } }
    var authorities: [TimestampAuthority] { didSet { defaults.set(try? JSONEncoder().encode(authorities), forKey: "timestampAuthorities") } }

    /// The real services; tests put a local one here.
    @ObservationIgnored var client = TimestampClient()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keys: SigningKeyStore

    /// The app's settings. The tests run inside the app: there it starts with everything off,
    /// whatever is switched on in this simulator.
    nonisolated static var stored: UserDefaults {
        let isTested = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        return isTested ? UserDefaults(suiteName: "zadur-tests") ?? .standard : .standard
    }

    init(defaults: UserDefaults = stored, keys: SigningKeyStore = KeychainSigningKey()) {
        self.defaults = defaults
        self.keys = keys
        signs = defaults.bool(forKey: "signsVersions")
        timestampsOn = defaults.bool(forKey: "timestamps")
        authorities = defaults.data(forKey: "timestampAuthorities").flatMap { try? JSONDecoder().decode([TimestampAuthority].self, from: $0) }
            ?? TimestampAuthority.defaults
        prepare()
    }

    /// Has the key ready if versions are to be signed. (It may not have been readable yet, right
    /// after the device started.)
    func prepare() {
        guard signs else {
            DeviceSigning.current = nil
            publicKey = nil
            problem = nil
            return
        }
        guard publicKey == nil else { return }
        do {
            let signer = try DeviceSigning.key(in: keys, device: AppModel.deviceName)
            // As on the Mac, a trial signature before the first real one.
            let trial = Data(UUID().uuidString.utf8)
            let info = SignatureInfo(armored: try signer.sign(trial, namespace: SSHSignature.gitNamespace), payload: trial, knownKeys: [signer.publicKey], date: Date())
            guard info.state == .good else { throw CocoaError(.coderInvalidValue) }
            DeviceSigning.current = signer
            publicKey = signer.publicKey
            problem = nil
        } catch {
            DeviceSigning.current = nil
            problem = error.localizedDescription
        }
    }

    /// Turned off, the key stays in the keychain: what it signed stays this device's.
    func setSigns(_ on: Bool) {
        signs = on
        prepare()
        if on, publicKey == nil { signs = false }  // the reason is in `problem`
        defaults.set(signs, forKey: "signsVersions")
    }

    /// Stamps a random checksum at each service: shows whether they answer (nothing of a book is sent).
    func testAuthorities() async -> [String] {
        var lines: [String] = []
        let checksum = Data(SHA256.hash(data: Data(UUID().uuidString.utf8)))
        for authority in authorities {
            do {
                let stamp = try await client.stamp(checksum, at: authority)
                let trusted = (try? RFC3161.verify(stamp.response, anchors: client.anchors))?.trusted == true
                lines.append("\(authority.name): ✓ \(stamp.time.formatted(date: .omitted, time: .standard))" + (trusted ? "" : " (Zertifikat nicht vertrauenswürdig)"))
            } catch {
                lines.append("\(authority.name): ✗ \(error.localizedDescription)")
            }
        }
        return lines
    }
}

/// Signatures, timestamps and proofs for the open book, as the Mac's BookSession+Proofs.swift.
/// The rules are ZadurKit's (`BookStamps`, `SignatureInfo`, `Proof`).
extension AppModel {
    /// What the book's stamps and signatures say; read whenever the book is. `opened`: just now,
    /// so stamps still to fetch are tried again.
    func loadProofInfo(opened: Bool = false) async {
        guard let book else { return }
        proofs.prepare()
        let stampBook = book.stamps(author: author)
        let found = await stampBook.all()
        let signatures = await book.signatures(of: versions.map(\.hash))
        guard book === self.book else { return }
        stamps = found
        pendingStamps = stampBook.pending.count
        var labels: [String: String] = [:]
        for signer in BookSigners(inBook: book.url).all() { labels[signer.fingerprint] = signer.label }
        if let own = proofs.publicKey { labels[own.fingerprint] = "dieses \(Self.deviceName)" }
        signerLabels = labels
        self.signatures = signatures
        if opened, pendingStamps > 0 { await fetchStamps() }
    }

    func loadSignatures(for commits: [String]) async {
        let missing = commits.filter { signatures[$0] == nil }
        guard let book, !missing.isEmpty else { return }
        let found = await book.signatures(of: missing)
        guard book === self.book else { return }
        signatures.merge(found) { _, new in new }
    }

    /// The writer turned signing on or off.
    func setSigns(_ on: Bool) async {
        proofs.setSigns(on)
        if on, let problem = proofs.problem { record("Signatur: \(problem)") }
        await loadProofInfo()
    }

    // MARK: Stamping

    /// After a version was made: says so if it should have been signed and isn't, and fetches the
    /// day's first stamp.
    func versionSaved() {
        noteUnsigned()
        sendByItself()
        stamp(daily: true)
        Task { await backUpIfDue() }
    }

    func milestoneSet() {
        noteUnsigned()
        sendByItself()
        stamp(daily: false)
    }

    private func noteUnsigned() {
        guard proofs.signs, let problem = proofs.problem ?? signingProblem else { return }
        signingProblem = nil
        status = "Gesichert, aber ohne Signatur: \(problem)"
        isProblem = true
    }

    /// Beside whatever else goes on: the writer needn't wait for the services.
    private func stamp(daily: Bool) {
        guard proofs.timestampsOn, let book else { return }
        let stampBook = book.stamps(author: author)
        Task {
            let time = BackgroundTime("Zeitstempel")
            defer { time.end() }
            let queued = (try? await stampBook.queueVersion(daily: daily)) ?? false
            if queued || !stampBook.pending.isEmpty { await fetchStamps() }
        }
    }

    /// Asks the services for every stamp still missing; what fails is tried again later.
    func fetchStamps() async {
        guard proofs.timestampsOn, !isStamping, let book else { return }
        isStamping = true
        let start = Date()
        let stampBook = book.stamps(author: author)
        let run = await stampBook.process(authorities: proofs.authorities, client: proofs.client)
        isStamping = false
        guard book === self.book else { return }
        pendingStamps = run.pending
        stampProblem = run.problems.isEmpty ? nil : run.problems.joined(separator: "\n")
        if run.stamped > 0 {
            stamps = await stampBook.all()
            sendByItself()
            record(String(format: "Zeitstempel (%d): %.3f s", run.stamped, Date().timeIntervalSince(start)))
        }
    }

    /// "Zeitstempel jetzt holen", for the book as it is now.
    func stampNow() async {
        guard let book else { return }
        if await hasUnsavedChanges() { await saveVersion() }
        do {
            try await book.stamps(author: author).queueVersion()
        } catch {
            stampProblem = error.localizedDescription
            return
        }
        while isStamping { try? await Task.sleep(for: .milliseconds(100)) }  // the day's first, say
        await fetchStamps()
    }

    // MARK: What the Verlauf and the proofs sheet show

    var lastStamp: StampRecord? { stamps.values.flatMap { $0 }.max { $0.time < $1.time } }

    var proofSummary: String {
        ProofSummary.text(signs: proofs.signs, timestampsOn: proofs.timestampsOn, isStamping: isStamping, pending: pendingStamps, last: lastStamp?.time)
    }

    // MARK: Proofs

    private func source(_ book: MobileBook) -> Proof.Source {
        Proof.Source(title: book.manifest.title, authors: book.manifest.authors, stamps: book.stamps(author: author))
    }

    private var proofSigner: Proof.Signer? {
        guard let signer = DeviceSigning.current else { return nil }
        return Proof.Signer(label: "Zadur-Schlüssel dieses \(Self.deviceName)s") { file in
            let signature = try signer.sign(Data(contentsOf: file), namespace: DetachedSignature.namespace)
            return DetachedSignature(sshSignature: Data(signature.utf8), of: file.lastPathComponent, by: signer.publicKey)
        }
    }

    /// A new folder with a name for the writer, where iOS cleans up by itself.
    private func proofFolder(_ name: String) throws -> URL {
        let outer = FileManager.default.temporaryDirectory.appendingPathComponent("nachweis-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outer, withIntermediateDirectories: true)
        return outer.appendingPathComponent(Self.folderName(for: name))
    }

    /// The proof of a version, as a folder to put where the writer wants it.
    func makeProof(for commit: String) async throws -> URL {
        guard let book else { throw CocoaError(.fileNoSuchFile) }
        await loadSignatures(for: [commit])
        let date = Date().formatted(.iso8601.year().month().day())
        return try await Proof.writeVersion(commit, of: source(book), stamps: stamps[commit] ?? [], signing: proofSigner,
                                            versionSignature: signatures[commit], to: proofFolder("Nachweis – \(book.title) – \(date)"),
                                            anchors: proofs.client.anchors)
    }

    /// The proof of a file that this book's stamps are for.
    func makeProof(forFile file: URL) async throws -> URL {
        guard let book else { throw CocoaError(.fileNoSuchFile) }
        let found = try await book.stamps().forFile(file)
        return try await Proof.writeFile(file, of: source(book), stamps: found, signing: proofSigner,
                                         to: proofFolder("Nachweis – \(file.deletingPathExtension().lastPathComponent)"), anchors: proofs.client.anchors)
    }

    /// "Datei prüfen …": was this file (e.g. a PDF sent to a publisher) stamped from this book?
    func check(file: URL) async throws -> (text: String, stamps: [StampRecord]) {
        guard let book else { throw CocoaError(.fileNoSuchFile) }
        return try await book.stamps().check(file: file, anchors: proofs.client.anchors)
    }
}
