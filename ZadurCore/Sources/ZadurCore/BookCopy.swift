import Foundation
import ZadurKit

extension Book {
    /// How often (every 100 ms) a copy waits for git to finish writing. Tests shorten it.
    static var lockChecks = 50

    /// Throws why `destination` can't take a copy of this book (taken, or inside the book).
    public func checkCopyDestination(_ destination: URL) throws {
        if BookCopy(of: url, to: destination).isInsideItself { throw CopyError.insideItself }
        if FileManager.default.fileExists(atPath: destination.path) { throw BookError.alreadyExists(destination) }
    }

    /// "Sichern unter …": the whole book in another place – every version, experiment,
    /// milestone, note, snapshot and feedback, and this Mac's state for it (last scene, backups,
    /// timestamps still to fetch). The original stays exactly as it is.
    ///
    /// With `keepServer`, the copy is the same book in another place and syncs like a second Mac.
    /// Without, it forgets the server and its key (the key itself stays, the original uses it):
    /// an independent book that can be connected to another server later.
    @discardableResult
    public func copy(to destination: URL, keepServer: Bool) async throws -> URL {
        try checkCopyDestination(destination)
        // A git command still writing (e.g. a push finishing) would leave a lock in the copy.
        for _ in 0..<Self.lockChecks where BookCopy.hasGitLocks(in: url) { try await Task.sleep(for: .milliseconds(100)) }

        let steps = BookCopy(of: url, to: destination)
        defer { steps.cleanUp() }
        try steps.begin()
        if FileManager.default.fileExists(atPath: steps.staging.appendingPathComponent(".git").path) {
            let copy = try Book(url: steps.staging)
            if let problem = await copy.git.integrityProblem() { throw CopyError.damaged(problem) }
            if !keepServer {
                try await copy.disconnect()
                try await copy.forgetZadurKey()
            }
        }
        try steps.finish()
        Self.markAsPackage(destination)
        return destination
    }
}
