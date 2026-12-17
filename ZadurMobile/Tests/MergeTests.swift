import XCTest
@testable import ZadurMobile
import ZadurKit

/// Merges the books that scripts/test-mobile-merge.sh lets the Mac make and merge (BookMaker's
/// `merges`), and compares: the phone has to ask the same questions and, given the same
/// answers, come out with the same version, byte for byte.
final class MergeTests: XCTestCase {
    /// As BookMaker writes it.
    private struct MergeCase: Decodable {
        struct Conflict: Decodable, Equatable {
            let path: String
            let kind: String
            let passages: [[String]]
        }
        let name: String
        let conflicts: [Conflict]
        let decisions: MergeDecisions
        let tree: String
        let message: String
    }

    private let author = Author(name: "Test", email: "test@example.com")!

    private func cases() throws -> [(URL, MergeCase)] {
        guard let path = ProcessInfo.processInfo.environment["ZADUR_MERGE_CASES"] else {
            throw XCTSkip("Nur mit scripts/test-mobile-merge.sh")
        }
        return try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil)
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("case.json").path) }
            .sorted { $0.path < $1.path }
            .map { ($0, try JSONDecoder().decode(MergeCase.self, from: Data(contentsOf: $0.appendingPathComponent("case.json")))) }
    }

    /// The phone's copy of a case's book, fresh, next to the server it came from.
    private func book(_ place: URL) throws -> MobileBook {
        let copy = place.appendingPathComponent("test-\(UUID().uuidString).crea")
        try FileManager.default.copyItem(at: place.appendingPathComponent("phone.crea"), to: copy)
        addTeardownBlock { try? FileManager.default.removeItem(at: copy) }
        return try MobileBook(url: copy)
    }

    /// Every file of the book outside `.git`.
    private func files(_ book: MobileBook) -> [String: Data] {
        var files: [String: Data] = [:]
        let names = FileManager.default.enumerator(atPath: book.url.path)?.allObjects as? [String] ?? []
        for name in names where !name.hasPrefix(".git/") {
            files[name] = FileManager.default.contents(atPath: book.url.appendingPathComponent(name).path)
        }
        return files
    }

    private func describe(_ conflict: MergeConflict) -> MergeCase.Conflict {
        var passages: [[String]] = []
        let kind: String
        switch conflict.kind {
        case .text(let segments):
            kind = "text"
            passages = segments.compactMap { if case .conflict(let main, let experiment) = $0 { [main, experiment] } else { nil } }
        case .deletedInMain: kind = "deletedHere"
        case .deletedInExperiment: kind = "deletedThere"
        case .whole: kind = "whole"
        }
        return MergeCase.Conflict(path: conflict.path, kind: kind, passages: passages)
    }

    /// What a sync does with the main version (save, fetch, bring in), without sending.
    private func undecided(_ book: MobileBook) throws -> BookMerge? {
        _ = try book.saveVersion(author: author)
        try book.repository.fetch(context: RemoteContext(credentials: GitCredentials()))
        if case .undecided(let merge) = try book.integrate(author: author) { return merge } else { return nil }
    }

    func testComesOutAsOnTheMac() throws {
        let cases = try cases()
        XCTAssertFalse(cases.isEmpty)
        for (place, expected) in cases {
            let book = try book(place)
            let before = book.repository.headCommit
            try XCTContext.runActivity(named: expected.name) { _ in
                let merge = try undecided(book)
                XCTAssertEqual((merge?.conflicts ?? []).map(describe).sorted { $0.path < $1.path }, expected.conflicts, expected.name)
                if let merge { _ = try book.finish(merge, expected.decisions, author: author) }

                XCTAssertNotEqual(book.repository.headCommit, before, expected.name)
                XCTAssertEqual(try book.repository.changedPaths(), [], "\(expected.name): files and version differ")
                XCTAssertFalse(book.repository.isBusy, expected.name)
                let version = try XCTUnwrap(book.repository.log(limit: 1).first)
                let missing = book.manifest.sceneIDs.filter { !FileManager.default.fileExists(atPath: book.sceneURL($0).path) }
                XCTAssertEqual(missing, [], "\(expected.name): scenes without a file")
                XCTAssertEqual(book.repository.find("HEAD^{tree}")?.hex, expected.tree, "\(expected.name): other files than on the Mac")
                XCTAssertEqual(book.repository.message(of: version.hash)?.trimmingCharacters(in: .whitespacesAndNewlines), expected.message, expected.name)
            }
        }
    }

    /// Asking changes nothing: neither the book's files nor its versions, however often.
    func testUndecidedMergeLeavesTheBookAlone() throws {
        for (place, expected) in try cases() where !expected.conflicts.isEmpty {
            let book = try book(place)
            let head = book.repository.headCommit, files = files(book)
            for _ in 0..<2 {
                XCTAssertNotNil(try undecided(book))
                XCTAssertEqual(book.repository.headCommit, head, expected.name)
                XCTAssertEqual(self.files(book), files, expected.name)
                XCTAssertEqual(try book.repository.changedPaths(), [], expected.name)
                XCTAssertFalse(book.repository.isBusy, expected.name)
            }
        }
    }

    /// A merge whose book went on meanwhile is refused, and nothing is lost.
    func testOutdatedMergeIsRefused() throws {
        for (place, expected) in try cases() where !expected.conflicts.isEmpty {
            let book = try book(place)
            let merge = try XCTUnwrap(undecided(book))
            let id = try XCTUnwrap(book.manifest.sceneIDs.last)
            var scene = try book.readScene(id)
            scene.body += "Inzwischen geschrieben.\n"
            try book.writeScene(scene)
            XCTAssertThrowsError(try book.finish(merge, expected.decisions, author: author), expected.name)
            _ = try book.saveVersion(author: author)
            XCTAssertThrowsError(try book.finish(merge, expected.decisions, author: author), expected.name)
            XCTAssertTrue(try book.readScene(id).body.hasSuffix("Inzwischen geschrieben.\n"), expected.name)
        }
    }

    func testMergeNeedsEveryDecision() throws {
        for (place, expected) in try cases() where !expected.conflicts.isEmpty {
            let book = try book(place)
            let merge = try XCTUnwrap(undecided(book))
            let head = book.repository.headCommit
            XCTAssertThrowsError(try book.finish(merge, MergeDecisions(), author: author), expected.name)
            XCTAssertEqual(book.repository.headCommit, head, expected.name)
            // Changing one's mind after a failed attempt still gives the Mac's result.
            _ = try book.finish(merge, expected.decisions, author: author)
            XCTAssertEqual(book.repository.find("HEAD^{tree}")?.hex, expected.tree, expected.name)
        }
    }

    /// Decisions survive the app's end, for the same two versions only.
    func testDecisionsAreRemembered() throws {
        for (place, expected) in try cases() where !expected.conflicts.isEmpty {
            let book = try book(place)
            let merge = try XCTUnwrap(undecided(book))
            let notes = MergeNotes(book: book.url)
            XCTAssertNil(notes.decisions(for: merge), expected.name)
            notes.save(expected.decisions, for: merge)

            let again = try XCTUnwrap(undecided(MobileBook(url: book.url)))
            XCTAssertEqual(notes.decisions(for: again), expected.decisions, expected.name)
            var scene = try book.readScene(XCTUnwrap(book.manifest.sceneIDs.last))
            scene.body += "Weitergeschrieben.\n"
            try book.writeScene(scene)
            if let later = try undecided(book) { XCTAssertNil(notes.decisions(for: later), expected.name) }
        }
    }

    /// The whole way: save, fetch, decide, merge, send.
    func testMergedVersionIsSent() async throws {
        let all = try cases()  // skips without them
        let (place, expected) = try XCTUnwrap(all.first { !$0.1.conflicts.isEmpty })
        let book = try book(place)
        // A server of its own, so the other tests' one stays as it is.
        let server = place.appendingPathComponent("server-\(UUID().uuidString).git")
        try FileManager.default.copyItem(at: place.appendingPathComponent("server.git"), to: server)
        addTeardownBlock { try? FileManager.default.removeItem(at: server) }
        let config = book.url.appendingPathComponent(".git/config")
        let text = try String(contentsOf: config, encoding: .utf8)
        try text.replacingOccurrences(of: "/server.git", with: "/" + server.lastPathComponent).write(to: config, atomically: true, encoding: .utf8)

        let fresh = try MobileBook(url: book.url)
        let found = try await fresh.sync(author: author, credentials: GitCredentials())
        guard case .undecided(let merge) = found.integration else { return XCTFail("\(found.integration)") }
        XCTAssertFalse(found.pushed)
        XCTAssertNotEqual(try GitRepository.open(server).resolve("refs/heads/main")?.hex, fresh.repository.headCommit, "nothing sent before deciding")
        _ = try fresh.finish(merge, expected.decisions, author: author)
        let sent = try await fresh.push(credentials: GitCredentials())
        XCTAssertTrue(sent)
        XCTAssertEqual(try GitRepository.open(server).resolve("refs/heads/main")?.hex, fresh.repository.headCommit)
        let result = try await fresh.sync(author: author, credentials: GitCredentials())
        guard case .upToDate = result.integration else { return XCTFail("\(result.integration)") }
        XCTAssertFalse(result.pushed)
    }
}
