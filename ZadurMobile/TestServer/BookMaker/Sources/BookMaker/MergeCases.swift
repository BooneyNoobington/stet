import Foundation
import ZadurCore

// Books that two sides went on writing, merged by the Mac: what Zadur mobile's merge has to come
// out the same as (ZadurMobile/Tests/MergeTests.swift, run by scripts/test-mobile-merge.sh).

/// What the Mac made of one case. MergeTests has the same type.
struct MergeCase: Codable {
    struct Conflict: Codable {
        let path: String
        let kind: String
        /// The passages both sides changed: this side's text, the server's.
        let passages: [[String]]
    }
    var name: String
    var conflicts: [Conflict] = []
    var decisions = MergeDecisions()
    /// The merged version's files, as git names them all together, and its message.
    var tree = ""
    var message = ""
}

struct MergeCaseMaker {
    let folder: URL
    let template: URL

    init(folder: URL) async throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        template = folder.appendingPathComponent("template.crea")
        let book = try await SampleBook.create(at: template)
        // Something to collide in besides scenes: a few more paragraphs, and a picture.
        for id in book.manifest.sceneIDs {
            var scene = try book.readScene(id)
            scene.body += "\n" + ["Niemand rief.", "Der Wind drehte sich, und das Wasser wurde dunkel.", "Sie wartete.", "Es roch nach Regen und nach altem Holz.", "Dann ging sie hinein.", "* * *", "* * *", "Am Morgen war alles still."].joined(separator: "\n\n") + "\n"
            try book.writeScene(scene)
        }
        try Data([0, 1, 2, 3]).write(to: template.appendingPathComponent("bild.png"))
        _ = try await book.saveVersion()
    }

    /// Both sides go on from the template; then the Mac merges the server's side into its own.
    func make(_ name: String, rng: inout SplitMix, here: (Book, inout SplitMix) async throws -> Void, there: (Book, inout SplitMix) async throws -> Void) async throws {
        let place = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let git = Git(directory: place)
        let (server, phone, mac, other) = (place.appendingPathComponent("server.git"), place.appendingPathComponent("phone.crea"), place.appendingPathComponent("mac.crea"), place.appendingPathComponent("other.crea"))
        try await git.run(["clone", "--quiet", "--bare", template.path, server.path])
        for clone in [mac, other] { try await git.run(["clone", "--quiet", "--branch", "main", server.path, clone.path]) }

        let theirs = try Book(url: other)
        try await there(theirs, &rng)
        guard try await theirs.saveVersion(subject: "Auf dem Server") != nil else { return try FileManager.default.removeItem(at: place) }
        try await theirs.git.run(["push", "--quiet", "origin", "HEAD:main"])

        let ours = try Book(url: mac)
        try await here(ours, &rng)
        guard try await ours.saveVersion(subject: "Hier") != nil else { return try FileManager.default.removeItem(at: place) }
        try FileManager.default.copyItem(at: mac, to: phone)

        try await ours.git.run(["fetch", "--quiet", "origin"])
        var result = MergeCase(name: name)
        if case .conflicts(let conflicts) = try await ours.mergeWithServer() {
            for conflict in conflicts {
                result.conflicts.append(Self.describe(conflict))
                switch conflict.kind {
                case .text(let segments):
                    for (index, segment) in segments.enumerated() {
                        guard case .conflict = segment else { continue }
                        result.decisions.passages[conflict.path, default: [:]][index] =
                            [.main, .experiment, .both, .custom("Eigene Worte, mit „Anführung“.")].randomElement(using: &rng)!
                    }
                case .deletedInMain, .deletedInExperiment:
                    result.decisions.wholeFile[conflict.path] = [.keep, .delete].randomElement(using: &rng)!
                case .whole:
                    result.decisions.wholeFile[conflict.path] = [.main, .experiment].randomElement(using: &rng)!
                }
            }
            for conflict in conflicts { try await ours.resolve(conflict.path, with: result.decisions.resolution(for: conflict)!) }
            try await ours.finishAdoption()
        }
        result.tree = try await ours.git.run(["rev-parse", "HEAD^{tree}"]).string.trimmingCharacters(in: .whitespacesAndNewlines)
        result.message = try await ours.git.run(["log", "-1", "--format=%B"]).string.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: place.appendingPathComponent("case.json"))
        let what = result.conflicts.isEmpty ? "ohne Nachfrage" : result.conflicts.map { "\($0.kind) \($0.path)" }.joined(separator: ", ")
        print("\(name): \(what)")
    }

    static func describe(_ conflict: MergeConflict) -> MergeCase.Conflict {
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

    // MARK: The cases

    func makeAll(random count: Int) async throws {
        var rng = SplitMix(state: 1)
        func title(_ book: Book, _ n: Int, _ title: String) throws {
            var scene = try book.readScene(book.manifest.sceneIDs[n])
            scene.title = title
            try book.writeScene(scene)
        }
        func paragraphs(_ book: Book, _ n: Int, _ change: (inout [String]) -> Void) throws {
            var scene = try book.readScene(book.manifest.sceneIDs[n])
            var paragraphs = scene.body.components(separatedBy: "\n\n")
            change(&paragraphs)
            scene.body = paragraphs.joined(separator: "\n\n")
            try book.writeScene(scene)
        }
        func none(_: Book, _: inout SplitMix) {}

        try await make("verschiedene-szenen", rng: &rng, here: { b, _ in try paragraphs(b, 0) { $0[0] += " Hier." } }, there: { b, _ in try paragraphs(b, 1) { $0[0] += " Dort." } })
        try await make("derselbe-absatz", rng: &rng, here: { b, _ in try paragraphs(b, 0) { $0[0] += " Hier." } }, there: { b, _ in try paragraphs(b, 0) { $0[0] += " Dort." } })
        try await make("zwei-stellen", rng: &rng, here: { b, _ in try paragraphs(b, 0) { $0[0] += " Hier."; $0[4] += " Hier." } }, there: { b, _ in try paragraphs(b, 0) { $0[0] += " Dort."; $0[4] += " Dort." } })
        try await make("zwei-nachbarn", rng: &rng, here: { b, _ in try paragraphs(b, 0) { $0[0] += " Hier."; $0[1] += " Hier." } }, there: { b, _ in try paragraphs(b, 0) { $0[0] += " Dort."; $0[1] += " Dort." } })
        // Two collisions with only a break between them count as one.
        func lines(_ text: String) -> (inout [String]) -> Void { { p in p[p.count - 4] += text; p[p.count - 1] = p[p.count - 1].replacingOccurrences(of: "still.", with: "still." + text) } }
        try await make("um-einen-trenner", rng: &rng, here: { b, _ in try paragraphs(b, 3, lines(" Hier.")) }, there: { b, _ in try paragraphs(b, 3, lines(" Dort.")) })
        try await make("titel-und-anfang", rng: &rng, here: { b, _ in try title(b, 0, "Neuer Titel") }, there: { b, _ in try paragraphs(b, 0) { $0[0] += " Dort." } })
        try await make("zwei-titel", rng: &rng, here: { b, _ in try title(b, 0, "Titel hier") }, there: { b, _ in try title(b, 0, "Titel dort") })
        try await make("hier-geloescht", rng: &rng, here: { b, _ in try b.deleteScene(b.manifest.sceneIDs[1]) }, there: { b, _ in try paragraphs(b, 1) { $0[0] += " Dort." } })
        try await make("dort-geloescht", rng: &rng, here: { b, _ in try paragraphs(b, 1) { $0[0] += " Hier." } }, there: { b, _ in try b.deleteScene(b.manifest.sceneIDs[1]) })
        try await make("beide-geloescht", rng: &rng, here: { b, _ in try b.deleteScene(b.manifest.sceneIDs[1]) }, there: { b, _ in try b.deleteScene(b.manifest.sceneIDs[1]) })
        try await make("dort-geloescht-ohne-streit", rng: &rng, here: { b, _ in try paragraphs(b, 0) { $0[0] += " Hier." } }, there: { b, _ in try b.deleteScene(b.manifest.sceneIDs[1]) })
        try await make("struktur", rng: &rng, here: { b, _ in
            let chapter = b.manifest.chapters[0].id
            try b.updateManifest { $0.updateChapter(chapter) { $0.title = "Hier umbenannt" } }
            _ = try b.addScene(toChapter: chapter)
        }, there: { b, _ in
            let chapter = b.manifest.chapters[1].id
            try b.updateManifest { $0.updateChapter(chapter) { $0.title = "Dort umbenannt" } }
            _ = try b.addScene(toChapter: chapter)
            try b.allowWord("Zadur")
        })
        try await make("anfuehrungszeichen", rng: &rng, here: { b, _ in try b.updateManifest { $0.wordGoal = 1000 } }, there: { b, _ in try b.updateManifest { $0.quotes = .en } })
        try await make("bild", rng: &rng, here: { b, _ in try Data([0, 9]).write(to: b.url.appendingPathComponent("bild.png")) }, there: { b, _ in try Data([0, 8]).write(to: b.url.appendingPathComponent("bild.png")) })
        try await make("wiki", rng: &rng, here: { b, _ in try wiki(b, " Hier.") }, there: { b, _ in try wiki(b, " Dort.") })
        try await make("wiki-geloescht", rng: &rng, here: { b, _ in try b.deleteWiki(b.wikiEntries()[0]) }, there: { b, _ in try wiki(b, " Dort.") })
        try await make("dasselbe", rng: &rng, here: { b, _ in try paragraphs(b, 0) { $0[0] += " Gleich." }; try title(b, 1, "Hier") }, there: { b, _ in try paragraphs(b, 0) { $0[0] += " Gleich." } })

        func wiki(_ book: Book, _ text: String) throws {
            var entry = book.wikiEntries()[0]
            entry.body = entry.body.trimmingCharacters(in: .newlines) + text + "\n"
            try book.saveWiki(entry)
        }
        for n in 0..<count {
            var rng = SplitMix(state: UInt64(1000 + n))
            try await make(String(format: "zufall-%03d", n), rng: &rng, here: edits, there: edits)
        }
    }

    /// A few changes a writer might make; often in the same places on both sides.
    private func edits(_ book: Book, _ rng: inout SplitMix) async throws {
        for _ in 0..<Int.random(in: 2...7, using: &rng) {
            let scenes = book.manifest.sceneIDs
            guard let id = scenes.prefix(2).randomElement(using: &rng), let chapter = book.manifest.chapters.randomElement(using: &rng) else { return }
            var scene = try book.readScene(id)
            var paragraphs = scene.body.components(separatedBy: "\n\n")
            let p = Int.random(in: 0..<min(4, paragraphs.count), using: &rng)
            switch Int.random(in: 0..<17, using: &rng) {
            case 0...3:
                var words = paragraphs[p].components(separatedBy: " ")
                words[Int.random(in: 0..<words.count, using: &rng)] = vocabulary.randomElement(using: &rng)!
                paragraphs[p] = words.joined(separator: " ")
            case 4: paragraphs[p] = paragraph(&rng)
            case 5: paragraphs.insert(paragraph(&rng), at: p)
            case 6: if paragraphs.count > 1 { paragraphs.remove(at: p) }
            case 7: scene.title = paragraph(&rng).components(separatedBy: " ").prefix(2).joined(separator: " ")
            case 8: scene.status = SceneStatus.allCases.randomElement(using: &rng)!
            case 9:
                try book.deleteScene(id)
                continue
            case 10:
                var new = try book.addScene(toChapter: chapter.id, after: chapter.sceneIDs.randomElement(using: &rng))
                new.title = "Neu"
                new.body = paragraph(&rng) + "\n"
                try book.writeScene(new)
                continue
            case 11:
                try book.updateManifest { $0.moveScene(id, toChapter: chapter.id, at: Int.random(in: 0...chapter.sceneIDs.count, using: &rng)) }
            case 12:
                let title = vocabulary.randomElement(using: &rng)!
                try book.updateManifest { $0.updateChapter(chapter.id) { $0.title = title } }
            case 13:
                try book.allowWord(vocabulary.randomElement(using: &rng)!)
            case 14:
                if Bool.random(using: &rng), var entry = book.wikiEntries().randomElement(using: &rng) {
                    entry.body = paragraph(&rng) + "\n"
                    try book.saveWiki(entry)
                } else if Bool.random(using: &rng), let entry = book.wikiEntries().randomElement(using: &rng) {
                    try book.deleteWiki(entry)
                }
            case 15:
                let style = QuoteStyle.allCases.randomElement(using: &rng)!
                try book.updateManifest { $0.quotes = style }
            default:
                _ = try book.addChapter(title: "Kapitel \(vocabulary.randomElement(using: &rng)!)", after: chapter.id)
            }
            scene.body = paragraphs.joined(separator: "\n\n")
            try book.writeScene(scene)
        }
    }
}
