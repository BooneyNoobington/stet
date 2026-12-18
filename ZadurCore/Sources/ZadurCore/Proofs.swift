import Foundation
import Security

// Receipts, timestamps and proofs are ZadurKit's (`BookStamps`, `Proof`), shared with Zadur
// mobile. Here: the Mac's book and signing setup.

extension Book {
    /// The book's receipts and timestamps, with the git program.
    public var stampBook: BookStamps {
        BookStamps(engine: git, url: url, fallbackName: manifest.authors.first ?? "Zadur")
    }

    public static let stampNotesRef = BookStamps.notesRef
    public static let legacyStampNotesRef = BookStamps.legacyNotesRef
    public typealias StampRun = BookStamps.Run

    public func receipt(for revision: String, header: String = Receipt.header) async throws -> Receipt {
        try await stampBook.receipt(for: revision, header: header)
    }

    public func stamps() async -> [String: [StampRecord]] { await stampBook.all() }

    public func stamps(forFile file: URL) async throws -> [StampRecord] { try await stampBook.forFile(file) }

    public var pendingStamps: [PendingStamp] { stampBook.pending }

    @discardableResult
    public func queueVersionStamp(_ revision: String = "HEAD", daily: Bool = false, now: Date = Date()) async throws -> Bool {
        try await stampBook.queueVersion(revision, daily: daily, now: now)
    }

    public func queueFileStamp(_ file: URL, revision: String = "HEAD", now: Date = Date()) async throws {
        try await stampBook.queueFile(file, revision: revision, now: now)
    }

    public func processStamps(authorities: [TimestampAuthority], client: TimestampClient) async -> StampRun {
        await stampBook.process(authorities: authorities, client: client)
    }
}

extension Proof {
    private static func source(_ book: Book) -> Source {
        Source(title: book.manifest.title, authors: book.manifest.authors, stamps: book.stampBook)
    }

    private static func signer(_ setup: SigningSetup?) -> Signer? {
        setup.map { setup in Signer(label: setup.label) { try await Signing.signDetached($0, with: setup) } }
    }

    /// For a version: its files in `Buch/`, the receipt, its stamps.
    public static func writeVersion(
        _ commit: String, of book: Book, stamps: [StampRecord], signing: SigningSetup?, versionSignature: SignatureInfo?,
        to folder: URL, anchors: [SecCertificate]? = nil
    ) async throws -> URL {
        try await writeVersion(commit, of: source(book), stamps: stamps, signing: signer(signing), versionSignature: versionSignature,
                               to: folder, anchors: anchors)
    }

    /// For an exported file: the file itself and its stamps.
    public static func writeFile(
        _ file: URL, of book: Book, stamps: [StampRecord], signing: SigningSetup?, to folder: URL, anchors: [SecCertificate]? = nil
    ) async throws -> URL {
        try await writeFile(file, of: source(book), stamps: stamps, signing: signer(signing), to: folder, anchors: anchors)
    }
}
