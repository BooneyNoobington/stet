import Foundation
import ZadurKit

/// The Mac's backups: the ZIP is made, checked and unpacked by macOS's `zip` and `unzip`; names,
/// lists and rotation are shared with the iPad (ZadurKit's `Backup`).
extension Backup {
    /// "Der Leuchtturm im Nebel – Backup 2026-11-20 1430.crea.zip"
    public static func fileName(for book: Book, date: Date = Date()) -> String {
        fileName(title: book.manifest.title, book: book.url, date: date)
    }

    /// Creates a backup in `folder` with the standard name.
    @discardableResult
    public static func create(_ book: Book, in folder: URL, date: Date = Date()) async throws -> URL {
        try await create(book, to: try freeFile(in: folder, title: book.manifest.title, book: book.url, date: date))
    }

    /// Creates a backup at exactly `file` (replacing it).
    @discardableResult
    public static func create(_ book: Book, to file: URL) async throws -> URL {
        let fm = FileManager.default
        let work = try workFolder("backup")
        defer { try? fm.removeItem(at: work) }

        let name = book.url.lastPathComponent
        let zip = work.appendingPathComponent("backup.zip")
        try await run("/usr/bin/zip", ["-q", "-r", "-y", "-X", zip.path, name,
                                       "-x", "\(name)/\(Book.localFolder)/*", "*.DS_Store"],
                      in: book.url.deletingLastPathComponent())
        try await verify(zip)

        if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        try fm.moveItem(at: zip, to: file)
        return file
    }

    /// Checks that a backup's archive is intact.
    public static func verify(_ zip: URL) async throws {
        do {
            try await run("/usr/bin/unzip", ["-tqq", zip.path], in: zip.deletingLastPathComponent())
        } catch {
            throw BackupError.damaged(zip)
        }
    }

    /// This book's backups in `folder`, newest first.
    public static func list(in folder: URL, for book: Book) -> [Info] {
        list(in: folder, title: book.manifest.title, book: book.url)
    }

    /// Keeps the newest `keep` backups of this book in `folder`; returns what was removed.
    @discardableResult
    public static func rotate(in folder: URL, for book: Book, keep: Int) throws -> [URL] {
        try rotate(in: folder, title: book.manifest.title, book: book.url, keep: keep)
    }

    /// Unpacks a backup into `folder` and returns the book. An existing book of the same name stays.
    /// A backup may come from someone else: nothing in it may point or land outside the book.
    public static func restore(_ zip: URL, into folder: URL) async throws -> URL {
        try await verify(zip)
        try ZipCheck.check(zip)
        let work = try workFolder("restore")
        defer { try? FileManager.default.removeItem(at: work) }
        try await run("/usr/bin/unzip", ["-qq", zip.path, "-d", work.path], in: work)
        let target = try place(unpacked: work, of: zip, into: folder)
        _ = try Book(url: target)  // valid book; also sets the Finder bundle bit
        return target
    }

    static func run(_ tool: String, _ arguments: [String], in folder: URL) async throws {
        let result: (Int32, String) = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: tool)
                process.arguments = arguments
                process.currentDirectoryURL = folder
                let errors = Pipe()
                process.standardError = errors
                process.standardOutput = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
        }
        guard result.0 == 0 else {
            throw BackupError.toolFailed(URL(fileURLWithPath: tool).lastPathComponent, result.1.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
