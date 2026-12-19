import PDFKit
import XCTest
@testable import ZadurMobile
@testable import ZadurKit

/// Exporting on the device, through the app's model: the files with iOS's own fonts and
/// hyphenation, the version saved first, the mark in the Verlauf and the file's timestamp. What's
/// in the files in detail, ZadurCore's BookExportTests check.
@MainActor
final class ExportTests: XCTestCase {
    private var folder: URL!
    private var model: AppModel!
    private var settings = (backups: false, stamps: false)
    private let author = Author(name: "Lene Test", email: "lene@example.com")!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = AppModel()
        settings = (model.backupSettings.automatic, model.proofs.timestampsOn)
        model.backupSettings.automatic = false
        model.proofs.timestampsOn = false
    }

    override func tearDown() async throws {
        if model.bookTitle != nil { await model.closeBook() }
        (model.backupSettings.automatic, model.proofs.timestampsOn) = settings
        model = nil
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: AppModel.exportsFolder)
    }

    private let text = """
    Der Wind kam von Westen. "Wo ist der Wärter?", fragte sie. {>>@Gisela: Zu direkt?<<}

    Die Leuchtturmwärterin stellte die Sturmlaterne auf das Fensterbrett und wartete, bis am Donnerstagnachmittag endlich das Versorgungsschiff kam.

    > Pegel: 4,20 Meter.
    """

    /// A book with something written since its last version, open in the app.
    private func openBook() async throws -> MobileBook {
        let book = try MobileBook.create(at: folder.appendingPathComponent("Sommer.crea"), title: "Sommer: ein Versuch", author: author)
        var scene = try book.readScene(book.manifest.sceneIDs[0])
        scene.body = text
        try book.writeScene(scene)
        await model.openBook(book.url)
        XCTAssertEqual(model.bookTitle, book.title, model.status)
        return try XCTUnwrap(model.book)
    }

    func testEveryFormat() async throws {
        let book = try await openBook(), before = try XCTUnwrap(book.repository.headCommit)
        for format in BookExport.formats {
            let found = await model.export(ExportOptions(format: format))
            let exported = try XCTUnwrap(found, "\(format.rawValue): \(model.status)")
            let head = try XCTUnwrap(book.repository.headCommit)
            XCTAssertEqual(exported.stamp.commit, head)
            XCTAssertEqual(exported.stamp.words, book.totalWords())
            XCTAssertEqual(exported.stamp.versionName, "Hauptfassung")
            XCTAssertGreaterThan(try Data(contentsOf: exported.file).count, 300)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: AppModel.exportsFolder.path).count, 1, "only the last export is kept")
            switch format {
            case .pdfBook, .pdfManuscript:
                let document = try XCTUnwrap(PDFDocument(url: exported.file)), all = document.string ?? ""
                XCTAssertTrue(all.contains("»Wo ist der Wärter?«") && all.contains("Pegel: 4,20 Meter."), all)
                XCTAssertTrue(all.contains("Fassung \(exported.stamp.shortCommit)"))
                XCTAssertFalse(all.contains("Gisela"))
            case .epub:
                let chapter = try XCTUnwrap(ZipArchive.Reader(exported.file).contents(of: "EPUB/text/ch001.xhtml", atMost: 1 << 20))
                XCTAssertTrue(String(decoding: chapter, as: UTF8.self).contains("»Wo ist der Wärter?«"))
                let css = try ZipArchive.Reader(exported.file).contents(of: "EPUB/styles/stylesheet1.css", atMost: 1 << 20)
                XCTAssertGreaterThan(css?.count ?? 0, 500, "Zadur's stylesheet is in the app")
            case .docx:
                XCTAssertTrue(try WordDocument.comments(in: exported.file).isEmpty)
            default:
                XCTAssertTrue(try String(contentsOf: exported.file, encoding: .utf8).contains("»Wo ist der Wärter?«"))
            }
        }
        let log = try book.repository.log(limit: 5)
        XCTAssertEqual(log.count, 2, "saved once, before the first export: \(log.map(\.subject))")
        XCTAssertEqual(log[1].hash, before)
        XCTAssertEqual(try book.repository.changedPaths(), [])
        XCTAssertFalse(model.isProblem, model.status)

        // Each one is marked, as on the Mac.
        let marks = model.milestones.filter(\.isExport)
        XCTAssertEqual(Set(marks.map(\.name)), Set(BookExport.formats.map { "Export: \($0.label)" }))
        XCTAssertTrue(marks.allSatisfy { $0.commit == log[0].hash })
        let book1 = try XCTUnwrap(marks.first { $0.tag.hasSuffix("-pdf-buch") })
        XCTAssertTrue(book1.tag.hasPrefix("export/2") && book1.note == "Datei: Sommer- ein Versuch.pdf", "\(book1)")
        XCTAssertEqual(AppModel.exportName(for: "Sommer", .pdfManuscript), "Sommer (Manuskript).pdf")
    }

    func testTheSameDayTwiceAndCommentsInWord() async throws {
        _ = try await openBook()
        var options = ExportOptions(format: .docx, quotes: model.defaultExportQuotes)
        options.commentsAsAnnotations = true
        _ = await model.export(options)
        let found = await model.export(options)
        let exported = try XCTUnwrap(found)
        XCTAssertEqual(try WordDocument.comments(in: exported.file).map(\.comment.author), ["Gisela"])
        let tags = model.milestones.filter(\.isExport).map(\.tag).sorted()
        XCTAssertEqual(tags.count, 2)
        XCTAssertTrue(tags[1].hasSuffix("-docx-2"), "\(tags)")
    }

    func testAnExperimentSaysSo() async throws {
        _ = try await openBook()
        await model.startExperiment(named: "Maras Sicht", carryChanges: true)
        let found = await model.export(ExportOptions(format: .pdfManuscript))
        let exported = try XCTUnwrap(found, model.status)
        XCTAssertTrue(exported.stamp.line.contains("(Maras Sicht)"))
        XCTAssertTrue(PDFDocument(url: exported.file)?.string?.contains("(Maras Sicht)") == true)
    }

    func testTheFileGetsItsTimestamp() async throws {
        let tsa = try TestTSA()
        model.proofs.client = tsa.client
        model.proofs.timestampsOn = true
        let services = model.proofs.authorities
        model.proofs.authorities = [TimestampAuthority(name: "Dienst A", url: "http://a.test")]
        defer { model.proofs.authorities = services }
        _ = try await openBook()
        let found = await model.export(ExportOptions(format: .epub))
        let exported = try XCTUnwrap(found, model.status)
        var stamps: [StampRecord] = []
        for _ in 0..<100 where stamps.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            stamps = await model.stamps(forFile: exported.file)
        }
        XCTAssertEqual(stamps.map(\.authority), ["Dienst A"])
        XCTAssertEqual(stamps.first?.fileName, "Sommer- ein Versuch.epub")
        let proof = try await model.makeProof(forFile: exported.file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: proof.appendingPathComponent("LIESMICH.txt").path))
    }

    /// A whole novel on the device's own terms: how long it takes, and that it's set like a book.
    func testANovel() throws {
        let body = Array(repeating: text, count: 40).joined(separator: "\n\n")
        let chapters = (1...30).map { Chapter(id: "c\($0)", title: "Kapitel \($0)", sceneIDs: ["s", "s"]) }
        let manifest = Manifest(title: "Roman", authors: ["Lene Test"], language: "de", structure: chapters.map { .chapter($0) })
        let content = BookContent(manifest: manifest, folder: folder) { SceneFile(id: $0, body: body) }
        let words = TextStats.words(in: body) * 60
        let stamp = ExportStamp(commit: "abcdef1234", date: Date(), versionName: "Hauptfassung", words: words)
        for format in BookExport.formats {
            let file = folder.appendingPathComponent("roman.\(format.rawValue)"), start = Date()
            try BookExport.write(content, options: ExportOptions(format: format), stamp: stamp, to: file)
            print("ZADUR-EXPORT \(words) words, \(format.rawValue): \(String(format: "%.2f", Date().timeIntervalSince(start))) s, \(PDFDocument(url: file)?.pageCount ?? 0) pages")
        }
        let set = BookTypesetter(BookDocument(content, options: ExportOptions(format: .pdfBook), stamp: stamp), design: .book, cover: nil).set()
        let rows = set.pages.flatMap(\.rows).map(\.row)
        XCTAssertGreaterThan(rows.filter(\.endsInHyphen).count, 0, "iOS hyphenates German")
        XCTAssertGreaterThan(set.pages.count, 100)
    }
}
