import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// The iPad's own ZIP code against macOS's `zip` and `unzip`: each reads what the other wrote.
final class ZipArchiveTests: TempDirTestCase {
    /// Names with umlauts and emoji, empty and large files, text that packs well and noise that doesn't.
    private func makeFolder(_ name: String = "Grüße 🌊.crea") throws -> URL {
        let folder = temp.appendingPathComponent(name)
        var noise = SystemRandomNumberGenerator()
        let random = { (count: Int) in Data((0..<count / 8).flatMap { _ in withUnsafeBytes(of: noise.next()) { Array($0) } }) }
        let files: [(String, Data)] = [
            ("manuscript.yaml", Data("format: 1\ntitle: Grüße\n".utf8)),
            ("scenes/k3v9qa.md", Data(String(repeating: "Der Wind kam von Westen. ", count: 4000).utf8)),
            ("scenes/leer.md", Data()),
            ("assets/Titelbild für später.jpg", random(300_000)),
            (".git/objects/ab/cdef", random(5_000)),
            (".git/objects/pack/pack-1.pack", random(6 << 20)),
            (".local/state.json", Data("{}".utf8)),
        ]
        for (path, data) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("wiki"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: folder.appendingPathComponent(".git/objects/ab/cdef").path)
        return folder
    }

    /// Every path in a folder with its contents ("" for a folder).
    private func contents(of folder: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            var isDirectory: ObjCBool = false
            let file = folder.appendingPathComponent(path)
            FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory)
            result[path.precomposedStringWithCanonicalMapping + (isDirectory.boolValue ? "/" : "")] = isDirectory.boolValue ? Data() : try Data(contentsOf: file)
        }
        return result
    }

    private func mode(_ file: URL) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int ?? 0
    }

    func testUnzipReadsWhatWeWrite() async throws {
        let folder = try makeFolder(), zip = temp.appendingPathComponent("a.zip")
        try ZipArchive.write(folder, to: zip) { $0 == ".local" }
        try ZipArchive.verify(zip)
        try ZipCheck.check(zip)
        try await Backup.run("/usr/bin/unzip", ["-tqq", zip.path], in: temp)
        let out = temp.appendingPathComponent("out")
        try await Backup.run("/usr/bin/unzip", ["-qq", zip.path, "-d", out.path], in: temp)
        var expected = try contents(of: folder)
        expected[".local/"] = nil
        expected[".local/state.json"] = nil
        let unpacked = out.appendingPathComponent(folder.lastPathComponent)
        XCTAssertEqual(try contents(of: unpacked), expected)
        XCTAssertEqual(try mode(unpacked.appendingPathComponent(".git/objects/ab/cdef")), 0o444)
        XCTAssertEqual(try mode(unpacked.appendingPathComponent("manuscript.yaml")), 0o644)
        // Dates survive, to ZIP's two seconds.
        let date = { (url: URL) in try XCTUnwrap(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) }
        XCTAssertEqual(try date(unpacked.appendingPathComponent("manuscript.yaml")).timeIntervalSince1970,
                       try date(folder.appendingPathComponent("manuscript.yaml")).timeIntervalSince1970, accuracy: 2.1)
        // The text got smaller, git's objects went in as they are.
        let entries = Dictionary(uniqueKeysWithValues: try ZipCheck.entries(of: zip).map { (($0.name as NSString).lastPathComponent, $0) })
        XCTAssertEqual(entries["k3v9qa.md"]?.method, 8)
        XCTAssertLessThan(try XCTUnwrap(entries["k3v9qa.md"]?.compressedSize), 5_000)
        XCTAssertEqual(entries["pack-1.pack"]?.method, 0)
    }

    func testWeReadWhatZipWrites() async throws {
        let folder = try makeFolder(), zip = temp.appendingPathComponent("b.zip"), out = temp.appendingPathComponent("out")
        try await Backup.run("/usr/bin/zip", ["-q", "-r", "-y", "-X", zip.path, folder.lastPathComponent], in: temp)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try ZipArchive.verify(zip)
        try ZipArchive.extract(zip, into: out)
        XCTAssertEqual(try contents(of: out.appendingPathComponent(folder.lastPathComponent)), try contents(of: folder))
    }

    /// More files than a plain ZIP can count, as in a book with a long history.
    func testManyEntries() async throws {
        let zip = temp.appendingPathComponent("viele.zip")
        let writer = try ZipWriter(creating: zip)
        for number in 0..<66_000 { try writer.add("f/\(number)", Data("\(number)".utf8), date: Date(timeIntervalSince1970: 1_795_000_000)) }
        try writer.close()
        let entries = try ZipCheck.entries(of: zip)
        XCTAssertEqual(entries.count, 66_000)
        XCTAssertEqual(entries.last?.name, "f/65999")
        try ZipArchive.verify(zip)
        try await Backup.run("/usr/bin/unzip", ["-tqq", zip.path], in: temp)
    }

    func testDamageIsNoticed() throws {
        let folder = try makeFolder(), zip = temp.appendingPathComponent("c.zip")
        try ZipArchive.write(folder, to: zip)
        let good = try Data(contentsOf: zip)
        let entries = try ZipCheck.entries(of: zip)
        for name in ["pack-1.pack", "k3v9qa.md"] {  // a stored and a deflated one
            let entry = try XCTUnwrap(entries.first { $0.name.hasSuffix(name) })
            var bad = good
            bad[Int(entry.offset) + 30 + entry.name.utf8.count + Int(entry.compressedSize) / 2] ^= 0x55
            try bad.write(to: zip)
            XCTAssertThrowsError(try ZipArchive.verify(zip), name) { XCTAssertEqual($0 as? ZipArchive.Problem, .damaged(entry.name)) }
        }
        try good.prefix(good.count - 400).write(to: zip)
        XCTAssertThrowsError(try ZipArchive.verify(zip), "cut off") { XCTAssertEqual($0 as? ZipCheck.Problem, .notAZip(zip)) }
    }

    /// A flipped byte anywhere, names and dates included: it's noticed, or it changes nothing
    /// in what's unpacked.
    func testDamageIsNoticedOrHarmless() throws {
        let folder = temp.appendingPathComponent("Klein.crea"), zip = temp.appendingPathComponent("klein.zip")
        for number in 0..<4 {
            let file = folder.appendingPathComponent(".git/objects/\(number)/Größe-\(number)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<60).map { UInt8(truncatingIfNeeded: $0 * 31 + number) }).write(to: file)
        }
        try Data(String(repeating: "Der Wind kam von Westen. ", count: 20).utf8).write(to: folder.appendingPathComponent("manuscript.yaml"))
        try ZipArchive.write(folder, to: zip)
        let good = try Data(contentsOf: zip), expected = try contents(of: folder)
        var noticed = 0, harmless = 0
        for at in stride(from: 0, to: good.count, by: 3) {
            for mask in [0x01, 0x55] as [UInt8] {
                var bad = good
                bad[at] ^= mask
                let file = temp.appendingPathComponent("schlecht.zip"), out = temp.appendingPathComponent("aus-\(at)-\(mask)")
                try bad.write(to: file)
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                do {
                    try ZipArchive.extract(file, into: out)
                    XCTAssertEqual(try contents(of: out.appendingPathComponent("Klein.crea")), expected, "byte \(at) of \(good.count)")
                    harmless += 1
                } catch {
                    noticed += 1
                }
                try FileManager.default.removeItem(at: out)
            }
        }
        XCTAssertGreaterThan(noticed, harmless)
    }

    /// An entry that unpacks to more than it says (a "ZIP bomb") stops at what it said.
    func testAnEntryCantBeLargerThanItSays() throws {
        let zip = temp.appendingPathComponent("bombe.zip")
        let writer = try ZipWriter(creating: zip)
        try writer.add("x", Data(count: 1 << 20))
        try writer.close()
        var bytes = try Data(contentsOf: zip)
        let directory = try XCTUnwrap(bytes.range(of: Data([0x50, 0x4b, 0x01, 0x02]))).lowerBound
        bytes.replaceSubrange(directory + 24..<directory + 28, with: [10, 0, 0, 0])
        try bytes.write(to: zip)
        XCTAssertThrowsError(try ZipArchive.verify(zip)) { XCTAssertEqual($0 as? ZipArchive.Problem, .damaged("x")) }
    }

    /// Links and paths out of the folder: refused before anything is unpacked.
    func testNothingLandsOutside() async throws {
        let source = temp.appendingPathComponent("quelle"), out = temp.appendingPathComponent("ziel/innen")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("link.md").path, withDestinationPath: "/etc/hosts")
        let linked = temp.appendingPathComponent("link.zip")
        try await Backup.run("/usr/bin/zip", ["-q", "-r", "-y", linked.path, "."], in: source)
        XCTAssertThrowsError(try ZipArchive.extract(linked, into: out)) { XCTAssertEqual($0 as? ZipCheck.Problem, .unsafeEntry(linked, "link.md")) }
        let upward = temp.appendingPathComponent("hoch.zip")
        let writer = try ZipWriter(creating: upward)
        try writer.add("../boese.txt", Data("x".utf8))
        try writer.close()
        XCTAssertThrowsError(try ZipArchive.extract(upward, into: out)) { XCTAssertEqual($0 as? ZipCheck.Problem, .unsafeEntry(upward, "../boese.txt")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.appendingPathComponent("ziel/boese.txt").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
    }

    // MARK: Backups across the two apps

    private func makeBook() async throws -> Book {
        let book = try await Book.create(at: temp.appendingPathComponent("Bücher/Der Leuchtturm.crea"), title: "Der Leuchtturm", author: "Test")
        var scene = try book.readScene(book.manifest.sceneIDs[0])
        scene.body = "Der Wind kam von Westen.\n"
        try book.writeScene(scene)
        try await book.saveVersion()
        scene.body = "Noch nicht gesichert.\n"
        try book.writeScene(scene)
        try FileManager.default.createDirectory(at: book.url.appendingPathComponent(".local"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: book.url.appendingPathComponent(".local/state.json"))
        return book
    }

    func testTheMacRestoresTheIPadsBackupAndBack() async throws {
        let book = try await makeBook()
        let head = await book.git.headCommit()
        let fromIPad = try Backup.pack(book.url)
        defer { try? FileManager.default.removeItem(at: fromIPad.deletingLastPathComponent()) }
        let onMac = try Book(url: try await Backup.restore(fromIPad, into: temp.appendingPathComponent("Mac")))
        let macHead = await onMac.git.headCommit(), problem = await onMac.git.integrityProblem()
        XCTAssertEqual(macHead, head)
        XCTAssertNil(problem)
        XCTAssertEqual(try onMac.readScene(onMac.manifest.sceneIDs[0]).body, "Noch nicht gesichert.\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: onMac.url.appendingPathComponent(".local").path))

        let fromMac = try await Backup.create(book, to: temp.appendingPathComponent("Mac.crea.zip"))
        let folder = temp.appendingPathComponent("iPad")
        let onIPad = try Book(url: try Backup.unpack(fromMac, into: folder))
        XCTAssertEqual(onIPad.url.lastPathComponent, "Der Leuchtturm.crea")
        let iPadHead = await onIPad.git.headCommit(), iPadProblem = await onIPad.git.integrityProblem()
        XCTAssertEqual(iPadHead, head)
        XCTAssertNil(iPadProblem)
        XCTAssertEqual(try Backup.unpack(fromMac, into: folder).lastPathComponent, "Der Leuchtturm (wiederhergestellt).crea", "the first one stays")

        let text = temp.appendingPathComponent("kein-buch.crea.zip")
        let writer = try ZipWriter(creating: text)
        try writer.add("notiz.txt", Data("Hallo".utf8))
        try writer.close()
        XCTAssertThrowsError(try Backup.unpack(text, into: folder)) {
            guard case Backup.BackupError.noBookInside = $0 else { return XCTFail("\($0)") }
        }
    }
}
