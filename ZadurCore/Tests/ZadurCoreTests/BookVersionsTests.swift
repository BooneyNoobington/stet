import XCTest
@testable import ZadurKit

/// How a scene's Verlauf orders versions and snapshots (`BookVersions.newestFirst`), the same
/// in both apps.
final class BookVersionsTests: XCTestCase {
    private func state(_ hash: String, _ minute: Int, snapshot: Bool) -> SceneVersion {
        let commit = GitCommit(hash: hash, parents: [], date: Date(timeIntervalSince1970: Double(minute) * 60), author: "T", subject: hash, body: "")
        return SceneVersion(commit: commit, path: "scenes/a.md", isSnapshot: snapshot)
    }

    func testSnapshotsGoAmongTheVersionsByDate() {
        // A snapshot from before the last version (made before it was saved) sits below it.
        let versions = [state("v3", 30, snapshot: false), state("v2", 20, snapshot: false), state("v1", 10, snapshot: false)]
        let snapshots = [state("s2", 35, snapshot: true), state("s1", 25, snapshot: true)]
        XCTAssertEqual(BookVersions.newestFirst(snapshots, versions).map(\.commit.hash), ["s2", "v3", "s1", "v2", "v1"])
    }

    func testAtTheSameSecondTheSnapshotComesFirst() {
        let versions = [state("v2", 20, snapshot: false), state("v1", 10, snapshot: false)]
        let snapshots = [state("s1", 20, snapshot: true)]
        XCTAssertEqual(BookVersions.newestFirst(snapshots, versions).map(\.commit.hash), ["s1", "v2", "v1"])
    }

    func testEachListKeepsItsOrder() {
        // Versions from another device can have older dates than the ones before them.
        let versions = [state("v3", 10, snapshot: false), state("v2", 30, snapshot: false), state("v1", 5, snapshot: false)]
        let snapshots = [state("s1", 20, snapshot: true)]
        XCTAssertEqual(BookVersions.newestFirst(snapshots, versions).map(\.commit.hash), ["s1", "v3", "v2", "v1"])
        XCTAssertEqual(BookVersions.newestFirst([], versions).map(\.id), ["v3", "v2", "v1"])
        XCTAssertEqual(BookVersions.newestFirst(snapshots, []).map(\.id), ["s1-s"])
    }
}
