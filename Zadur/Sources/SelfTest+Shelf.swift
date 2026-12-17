import AppKit
import SwiftUI
import ZadurCore

/// Part of `Zadur --selftest-typing`: the start screen's shelf, in a window of its own and with
/// the test's own books, never the writer's. Titles and authors come from the manifests; a book
/// with a cover shows it, one without gets a drawn title page, one that's gone stays, faded; a
/// cover set on a closed book from the shelf shows there and waits for the book's next version.
extension SelfTest {
    @MainActor
    static func shelfChecks(work: URL) async -> (report: [String: Any], failures: [String]) {
        var report: [String: Any] = [:]
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) {
            report[name] = ok
            if !ok { failures.append(name) }
        }

        let folder = work.appendingPathComponent("Regal", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lighthouseURL = folder.appendingPathComponent("Der Leuchtturm.crea")
        let summerURL = folder.appendingPathComponent("Ein Sommer am See.crea")
        let goneURL = folder.appendingPathComponent("Verschollen.crea")
        guard let lighthouse = try? await Book.create(at: lighthouseURL, title: "Der Leuchtturm", author: "Lea Beispiel"),
              (try? await Book.create(at: summerURL, title: "Ein Sommer am See", author: "Paul Muster")) != nil
        else {
            check(false, "shelfBooksCreated")
            return (report, failures)
        }
        let picture = folder.appendingPathComponent("Titelbild.png")
        check(writeTestCover(to: picture), "shelfTestCoverDrawn")
        try? lighthouse.setCover(from: picture)

        let entries = [lighthouseURL, summerURL, goneURL].map(ShelfEntry.read)
        check(entries.map(\.title) == ["Der Leuchtturm", "Ein Sommer am See", "Verschollen"], "shelfTitles")
        check(entries[0].authors == ["Lea Beispiel"] && entries[1].authors == ["Paul Muster"], "shelfAuthors")
        check(entries[0].coverURL != nil && entries[0].coverDate != nil, "shelfCoverFound")
        check(entries[1].coverURL == nil && !entries[1].isMissing, "shelfTitlePageWithoutCover")
        check(entries[2].isMissing && entries[2].coverURL == nil, "shelfBookGone")

        // The start screen, with these three books, in a window of its own.
        let model = AppModel.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Regaltest"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WelcomeView(model: model, books: [lighthouseURL, summerURL, goneURL]))
        window.center()
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(1500))  // the shelf reads the books, then the cover
        let (columns, coverWidth) = WelcomeView.layout(width: 1000)
        report["shelfColumnsAt1000"] = columns
        report["shelfCoverWidthAt1000"] = Int(coverWidth)
        check(columns >= 5 && coverWidth >= 124 && coverWidth <= 160, "shelfLayout")
        if let folder = pictureFolder { await render(window, to: folder.appendingPathComponent("shelf.png")) }

        // A cover for the closed book, as the shelf's menu or a dropped picture sets it.
        let revision = model.shelfRevision
        model.setCover(ofBookAt: summerURL, from: picture)
        check(model.shelfRevision == revision + 1 && ShelfEntry.read(summerURL).coverURL != nil, "shelfCoverOnClosedBook")
        let waiting = (try? await Book(url: summerURL).git.changedPaths()) ?? []
        check(waiting.contains(Manifest.fileName), "shelfCoverWaitsForNextVersion")
        model.removeCover(ofBookAt: summerURL)
        check(ShelfEntry.read(summerURL).coverURL == nil, "shelfCoverRemoved")
        try? await Task.sleep(for: .milliseconds(300))
        window.close()
        return (report, failures)
    }

    /// A cover for the test: a dark blue page with a light band and a title.
    private static func writeTestCover(to url: URL) -> Bool {
        let image = NSImage(size: NSSize(width: 600, height: 900), flipped: false) { rect in
            NSColor(calibratedRed: 0.11, green: 0.19, blue: 0.32, alpha: 1).setFill()
            rect.fill()
            NSColor(calibratedRed: 0.93, green: 0.82, blue: 0.55, alpha: 1).setFill()
            NSRect(x: 0, y: rect.height * 0.60, width: rect.width, height: rect.height * 0.07).fill()
            let title = NSAttributedString(string: "DER\nLEUCHTTURM", attributes: [
                .font: NSFont.systemFont(ofSize: 66, weight: .heavy), .foregroundColor: NSColor.white,
            ])
            title.draw(at: NSPoint(x: 50, y: rect.height * 0.28))
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return false }
        return (try? png.write(to: url)) != nil
    }
}
