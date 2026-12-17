import XCTest
@testable import ZadurKit

/// The version message both apps write (`VersionMessage`), without git: what changed is given.
final class VersionMessageTests: XCTestCase {
    private func scene(_ id: String, _ title: String?, _ body: String) -> SceneFile {
        SceneFile(id: id, body: body, title: title)
    }

    private func data(_ scene: SceneFile) -> Data { Data(scene.serialized().utf8) }

    func testEditedNewAndRemovedScenes() {
        let manifest = Manifest(title: "Sommer", authors: ["Lea"], language: "de")
        let steg = scene("a1", "Am Steg", "Der Bus hielt.\n")
        let damals = scene("b2", "Damals", "Eins zwei drei.\n")
        let now: [String: SceneFile] = [
            "a1": scene("a1", "Am Steg", "Der Bus hielt nur einmal.\n"),
            "c3": scene("c3", "Gewitter", "Es donnerte.\n"),
        ]
        let changed = ["scenes/c3.md", "scenes/a1.md", "scenes/b2.md", "wiki/lene.md", "feedback/x.md", "assets/cover.jpg"]
        XCTAssertEqual(VersionMessage.comparedPaths(changed), ["scenes/a1.md", "scenes/b2.md", "scenes/c3.md"])

        let message = VersionMessage(
            changed: changed, manifest: manifest,
            before: ["scenes/a1.md": data(steg), "scenes/b2.md": data(damals)],
            scene: { now[$0] }, totalWords: 120, activeMinutes: 7
        )
        XCTAssertEqual(message.subject, "Bearbeitet: „Am Steg“ · Neu: „Gewitter“ · Entfernt: „Damals“ · Feedback · Wiki · +1 Wörter")
        XCTAssertEqual(message.trailers, ["Crea-Words: 120", "Crea-Words-Delta: +1", "Crea-Active-Minutes: 7", "Crea-Scenes: a1,b2,c3"])
        XCTAssertEqual(message.wordsDelta, 1, "+2 edited, -3 removed, +2 new")
        XCTAssertEqual(message.text, message.subject + "\n\n" + message.trailers.joined(separator: "\n") + "\n")
    }

    func testOnlyTheWordListOrTheStructure() throws {
        var manifest = Manifest(title: "Sommer", authors: ["Lea"], language: "de")
        let before = Data(manifest.yaml().utf8)
        manifest.words = ["Seehaus"]
        let words = VersionMessage(changed: [Manifest.fileName], manifest: manifest, before: [Manifest.fileName: before], scene: { _ in nil }, totalWords: 0)
        XCTAssertEqual(words.subject, "Wörterbuch")
        XCTAssertEqual(words.trailers, ["Crea-Words: 0", "Crea-Words-Delta: 0"])

        manifest.title = "Ein Sommer"
        let structure = VersionMessage(changed: [Manifest.fileName], manifest: manifest, before: [Manifest.fileName: before], scene: { _ in nil }, totalWords: 0)
        XCTAssertEqual(structure.subject, "Struktur geändert")
    }

    func testOwnSubjectManyTitlesAndNothingKnown() {
        let manifest = Manifest(title: "Sommer", authors: ["Lea"], language: "de")
        let own = VersionMessage(
            changed: ["scenes/a1.md"], manifest: manifest, before: [:], scene: { self.scene($0, nil, "Zwei Wörter\n") },
            totalWords: 2, subject: "Meilenstein", extraTrailers: ["Crea-Merged-From: x"]
        )
        XCTAssertEqual(own.subject, "Meilenstein · +2 Wörter")
        XCTAssertEqual(own.trailers.last, "Crea-Merged-From: x")

        XCTAssertEqual(VersionMessage.list(["A", "B", "C"]), "„A“, „B“, „C“")
        XCTAssertEqual(VersionMessage.list(["A", "B", "C", "D", "E"]), "„A“, „B“ und 3 weitere")
        XCTAssertEqual(VersionMessage(changed: ["assets/x.jpg"], manifest: manifest, before: [:], scene: { _ in nil }, totalWords: 0).subject, "Sonstige Änderungen")
    }
}
