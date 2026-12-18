import Foundation
import Security

// MARK: - Receipt ("Beleg")

/// Every file of one version with its SHA-256, in the format of `shasum -a 256`, so anyone
/// can check the files without Zadur. The receipt's own SHA-256 is what gets timestamped:
/// the services see that checksum only, never text.
public struct Receipt: Equatable {
    public let commit: String
    public let text: String
    public let paths: [String]
    public var data: Data { Data(text.utf8) }
    public var digest: Data { data.sha256 }

    /// The first line (Crea spec §10.2). Stet 1.0 wrote `Stet-Beleg 1`; versions it stamped
    /// keep that header, so their receipts still give the stamped checksum.
    public static let header = "Crea-Receipt 1"
    public static let legacyHeader = "Stet-Beleg 1"
}

// MARK: - Stamps, kept in git notes

/// One authority's stamp, attached to a version as a line in the `crea-stamps` notes (which
/// travel with the book to the server and into backups; Stet 1.0's `stet-stamps` are read too).
public struct StampRecord: Equatable, Identifiable {
    public enum Kind: String, Codable {
        /// The version's receipt.
        case version
        /// An exported file, by its own SHA-256.
        case file
    }

    public let kind: Kind
    public let commit: String
    public let authority: String
    public let time: Date
    public let digest: Data
    public let response: Data
    public let fileName: String?

    public var id: String { "\(commit)-\(kind.rawValue)-\(authority)-\(digest.hex)-\(time.timeIntervalSince1970)" }

    public init(kind: Kind, commit: String, authority: String, time: Date, digest: Data, response: Data, fileName: String? = nil) {
        self.kind = kind
        self.commit = commit
        self.authority = authority
        self.time = time
        self.digest = digest
        self.response = response
        self.fileName = fileName
    }

    private static let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    package var line: String {
        var fields = ["crea-stamp", "1", kind.rawValue,
                      authority.addingPercentEncoding(withAllowedCharacters: Self.allowed) ?? "?",
                      ISO8601DateFormatter().string(from: time), digest.hex, response.base64EncodedString()]
        if let fileName { fields.append(fileName.addingPercentEncoding(withAllowedCharacters: Self.allowed) ?? "?") }
        return fields.joined(separator: " ")
    }

    init?(line: Substring, commit: String) {
        let f = line.split(separator: " ").map(String.init)
        guard f.count >= 7, f[0] == "crea-stamp" || f[0] == "stet-stamp", f[1] == "1", let kind = Kind(rawValue: f[2]),
              let time = ISO8601DateFormatter().date(from: f[4]), let digest = Data(hex: f[5]),
              let response = Data(base64Encoded: f[6])
        else { return nil }
        self.init(kind: kind, commit: commit, authority: f[3].removingPercentEncoding ?? f[3], time: time,
                  digest: digest, response: response, fileName: f.count > 7 ? f[7].removingPercentEncoding : nil)
    }

    /// Checks the authority's signature and that the stamp is for this record's checksum.
    public func verify(anchors: [SecCertificate]? = nil) -> TimestampVerification? {
        guard let verification = try? RFC3161.verify(response, anchors: anchors), verification.digest == digest else { return nil }
        return verification
    }
}

/// A stamp still to fetch (offline, or a service didn't answer). Kept per device in `.local/`.
public struct PendingStamp: Codable, Equatable {
    public var kind: StampRecord.Kind
    public var commit: String
    public var digest: String
    public var fileName: String?
    public var created: Date
    /// Authorities (by URL) that have answered.
    public var done: [String] = []
    public var failures: [String: Int] = [:]
}

struct StampState: Codable {
    var lastDaily: Date?
    var pending: [PendingStamp] = []
}

/// A book's receipts and timestamps, the same on the Mac and on the device; the git work is the
/// engine's (DESIGN.md §14, §16).
public struct BookStamps {
    public let engine: any GitEngine
    /// The book's folder.
    public let url: URL
    /// Who writes the notes when git knows nobody (the book's first author).
    public let fallbackName: String

    public init(engine: any GitEngine, url: URL, fallbackName: String) {
        self.engine = engine
        self.url = url
        self.fallbackName = fallbackName
    }

    public static let notesRef = "refs/notes/crea-stamps"
    /// Where Stet 1.0 kept stamps: still read, and synced for Macs that haven't updated.
    public static let legacyNotesRef = "refs/notes/stet-stamps"
    /// After this many failed tries a service is skipped for that stamp.
    static let maxAttempts = 20
    /// Files read from the history at once, so a book full of pictures doesn't fill the memory.
    private static let batch = 64

    public enum StampError: Error, LocalizedError {
        case noSuchVersion(String)
        public var errorDescription: String? {
            if case .noSuchVersion(let revision) = self { return "Die Version „\(revision)“ gibt es nicht." }
            return nil
        }
    }

    private func commit(_ revision: String) async throws -> String {
        guard let commit = await engine.resolve(revision + "^{commit}") else { throw StampError.noSuchVersion(revision) }
        return commit
    }

    // MARK: Receipts

    /// A version's files in git's order (by the bytes of their paths). A path with a line break
    /// doesn't fit into a receipt's lines.
    private func entries(_ commit: String) async throws -> [(path: String, id: String)] {
        try await engine.files(at: commit).filter { !$0.key.contains("\n") }
            .map { (path: $0.key, id: $0.value) }
            .sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }

    /// The receipt of a version; the same version always gives the same receipt, on every device.
    public func receipt(for revision: String, header: String = Receipt.header) async throws -> Receipt {
        let commit = try await commit(revision)
        let entries = try await entries(commit)
        var checksums: [String: String] = [:]
        let ids = Array(Set(entries.map(\.id)))
        for start in stride(from: 0, to: ids.count, by: Self.batch) {
            for (id, data) in try await engine.blobs(Array(ids[start..<min(start + Self.batch, ids.count)])) { checksums[id] = data.sha256.hex }
        }
        var lines = [header, "Version \(commit)", ""]
        for entry in entries { lines.append("\(checksums[entry.id] ?? Data().sha256.hex)  \(entry.path)") }
        return Receipt(commit: commit, text: lines.joined(separator: "\n") + "\n", paths: entries.map(\.path))
    }

    /// Writes a version's files into `folder`, byte for byte as the receipt lists them.
    func writeFiles(of commit: String, to folder: URL) async throws {
        let entries = try await entries(commit)
        for start in stride(from: 0, to: entries.count, by: Self.batch) {
            let some = entries[start..<min(start + Self.batch, entries.count)]
            let contents = try await engine.blobs(Array(Set(some.map(\.id))))
            for entry in some {
                // A book may come from someone else: nothing is written outside the folder.
                let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
                guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { continue }
                let target = parts.reduce(folder) { $0.appendingPathComponent(String($1)) }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (contents[entry.id] ?? Data()).write(to: target)
            }
        }
    }

    // MARK: Stamps in the notes

    /// All stamps of the book, by commit (from the Crea notes and Stet 1.0's).
    public func all() async -> [String: [StampRecord]] {
        var result: [String: [StampRecord]] = [:]
        for ref in [Self.notesRef, Self.legacyNotesRef] {
            for (commit, text) in await engine.notes(in: ref) {
                for record in text.split(separator: "\n").compactMap({ StampRecord(line: $0, commit: commit) })
                where !(result[commit] ?? []).contains(record) { result[commit, default: []].append(record) }
            }
        }
        return result.mapValues { $0.sorted { $0.time < $1.time } }
    }

    func add(_ records: [StampRecord], to commit: String) async throws {
        var lines = await engine.notes(in: Self.notesRef)[commit]?.split(separator: "\n").map(String.init) ?? []
        for record in records where !lines.contains(record.line) { lines.append(record.line) }
        try await engine.setNote(lines.joined(separator: "\n") + "\n", on: commit, in: Self.notesRef, fallbackName: fallbackName)
    }

    /// Stamps of a file (e.g. a PDF sent to a publisher), found by its content.
    public func forFile(_ file: URL) async throws -> [StampRecord] {
        let digest = try Data(contentsOf: file).sha256
        return await all().values.flatMap { $0 }.filter { $0.digest == digest }.sorted { $0.time < $1.time }
    }

    // MARK: Stamps still to fetch

    private var stateURL: URL { url.appendingPathComponent(".local").appendingPathComponent("zadur-stamps.json") }
    /// Stet 1.0's name for it; read once and replaced by the next save.
    private var legacyStateURL: URL { url.appendingPathComponent(".local").appendingPathComponent("stamps.json") }

    func loadState() -> StampState {
        for file in [stateURL, legacyStateURL] {
            if let data = try? Data(contentsOf: file), let state = try? JSONDecoder().decode(StampState.self, from: data) { return state }
        }
        return StampState()
    }

    func saveState(_ state: StampState) {
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateURL, options: .atomic) }
        try? FileManager.default.removeItem(at: legacyStateURL)
    }

    public var pending: [PendingStamp] { loadState().pending }

    /// Queues a stamp of a version's receipt. With `daily`, only if none was queued today.
    @discardableResult
    public func queueVersion(_ revision: String = "HEAD", daily: Bool = false, now: Date = Date()) async throws -> Bool {
        func isDone(_ state: StampState) -> Bool { daily && state.lastDaily.map { Calendar.current.isDate($0, inSameDayAs: now) } == true }
        if isDone(loadState()) { return false }
        let receipt = try await receipt(for: revision)
        var state = loadState()  // it may have changed meanwhile
        if isDone(state) { return false }
        if !state.pending.contains(where: { $0.kind == .version && $0.commit == receipt.commit }) {
            state.pending.append(PendingStamp(kind: .version, commit: receipt.commit, digest: receipt.digest.hex, created: now))
        }
        if daily { state.lastDaily = now }
        saveState(state)
        return true
    }

    /// Queues a stamp of an exported file (its own SHA-256), attached to the exported version.
    public func queueFile(_ file: URL, revision: String = "HEAD", now: Date = Date()) async throws {
        let digest = try Data(contentsOf: file).sha256
        let commit = try await commit(revision)
        var state = loadState()
        if !state.pending.contains(where: { $0.digest == digest.hex }) {
            state.pending.append(PendingStamp(kind: .file, commit: commit, digest: digest.hex, fileName: file.lastPathComponent, created: now))
        }
        saveState(state)
    }

    public struct Run: Equatable {
        public var stamped = 0
        public var problems: [String] = []
        public var pending = 0
    }

    /// Asks each authority for every queued stamp; what fails stays queued for next time. What's
    /// done is written down after each stamp: iOS may end the app in between, and new ones may
    /// be queued meanwhile.
    public func process(authorities: [TimestampAuthority], client: TimestampClient) async -> Run {
        var run = Run()
        guard !authorities.isEmpty else {
            run.pending = pending.count
            return run
        }
        for var item in pending {
            guard let digest = Data(hex: item.digest) else { continue }
            var records: [(StampRecord, String)] = []
            for authority in authorities where !item.done.contains(authority.url) && (item.failures[authority.url] ?? 0) < Self.maxAttempts {
                do {
                    let stamp = try await client.stamp(digest, at: authority)
                    records.append((StampRecord(kind: item.kind, commit: item.commit, authority: authority.name, time: stamp.time,
                                                digest: digest, response: stamp.response, fileName: item.fileName), authority.url))
                } catch {
                    item.failures[authority.url, default: 0] += 1
                    let message = error.localizedDescription
                    if !run.problems.contains(message) { run.problems.append(message) }
                }
            }
            if !records.isEmpty {
                do {
                    try await add(records.map(\.0), to: item.commit)
                    item.done += records.map(\.1)
                    run.stamped += records.count
                } catch {
                    run.problems.append(error.localizedDescription)
                }
            }
            var state = loadState()
            if let index = state.pending.firstIndex(where: { $0.kind == item.kind && $0.commit == item.commit && $0.digest == item.digest }) {
                state.pending[index] = item
            }
            state.pending.removeAll { item in
                authorities.allSatisfy { item.done.contains($0.url) || (item.failures[$0.url] ?? 0) >= Self.maxAttempts }
            }
            saveState(state)
        }
        run.pending = pending.count
        return run
    }
}

// MARK: - What both apps say about a book's signatures and stamps

extension Array where Element == StampRecord {
    /// One line per stamp: the service, the time, an exported file's name.
    public var text: String {
        map { "\($0.authority): \($0.time.formatted(date: .numeric, time: .standard))" + ($0.fileName.map { " – \($0)" } ?? "") }
            .joined(separator: "\n")
    }
}

public enum ProofSummary {
    /// "Signiert · Stempel heute 14:05".
    public static func text(signs: Bool, timestampsOn: Bool, isStamping: Bool, pending: Int, last: Date?) -> String {
        var parts = [signs ? "Signiert" : "Nicht signiert"]
        if !timestampsOn {
            parts.append("Zeitstempel aus")
        } else if isStamping {
            parts.append("Stempel wird geholt …")
        } else if pending > 0 {
            parts.append("\(pending) Stempel ausstehend")
        } else if let last {
            parts.append("Stempel " + relative(last))
        } else {
            parts.append("noch kein Stempel")
        }
        return parts.joined(separator: " · ")
    }

    public static func relative(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? "heute \(date.formatted(date: .omitted, time: .shortened))"
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}

extension BookStamps {
    /// "Datei prüfen …": whether this book's stamps are for `file` (e.g. a PDF sent to a
    /// publisher), in words, and the stamps.
    public func check(file: URL, anchors: [SecCertificate]? = nil) async throws -> (text: String, stamps: [StampRecord]) {
        let found = try await forFile(file)
        let name = file.lastPathComponent
        guard let first = found.first else {
            return ("Für „\(name)“ gibt es in diesem Buch keinen Zeitstempel. Schon ein einziges geändertes Zeichen ergibt eine andere Prüfsumme – oder die Datei stammt aus einem Export ohne Zeitstempel.", [])
        }
        let unchecked = found.filter { $0.verify(anchors: anchors)?.trusted != true }.count
        var text = "„\(name)“ ist genau die Datei, die am \(first.time.formatted(date: .long, time: .shortened)) gestempelt wurde"
        text += first.fileName.map { $0 == name ? "." : " (damals „\($0)“)." } ?? "."
        text += "\n\n" + found.text
        if unchecked > 0 { text += "\n\n\(unchecked) der Stempel ließen sich auf diesem Gerät nicht vollständig prüfen." }
        return (text, found)
    }
}
