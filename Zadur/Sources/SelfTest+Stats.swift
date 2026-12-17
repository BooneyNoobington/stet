import AppKit
import SwiftUI
import ZadurCore

/// Part of `Zadur --selftest-typing`: the statistics and the timeline, the views Zadur mobile
/// shows too (`WritingStatsView`, `StoryTimelineView`), with a book of the test's own: two
/// versions, a scene in July 1998 and one that jumps back to 1978.
extension SelfTest {
    @MainActor
    static func statsChecks(work: URL) async -> (report: [String: Any], failures: [String]) {
        var report: [String: Any] = [:]
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) {
            report[name] = ok
            if !ok { failures.append(name) }
        }

        let url = work.appendingPathComponent("Statistik", isDirectory: true).appendingPathComponent("Am See.crea")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let book = try? await Book.create(at: url, title: "Am See", author: "Lea Beispiel"),
              let chapter = book.manifest.chapters.first?.id, var first = try? book.readScene(book.manifest.sceneIDs[0])
        else {
            check(false, "statsBookCreated")
            return (report, failures)
        }
        first.body = "Der Bus hielt nur einmal am Tag am See.\n"
        first.factList = [Fact("Datum", "14.7.1998"), Fact("Uhrzeit", "10:15"), Fact("Ort", "Steg")]
        _ = try? book.writeScene(first)
        _ = try? await book.saveVersion(activeMinutes: 7)
        if var second = try? book.addScene(toChapter: chapter, after: first.id) {
            second.body = "Damals war der Steg noch neu, und das Seehaus stand leer.\n"
            second.factList = [Fact("Datum", "Sommer 1978")]
            _ = try? book.writeScene(second)
        }
        _ = try? await book.saveVersion(activeMinutes: 5)

        let stats = try? await book.writingStats()
        let today = stats?.day(Date())
        report["statsToday"] = today.map { "\($0.words) Wörter, \($0.minutes) Min., \($0.versions) Versionen" } ?? "–"
        check(today?.words == book.totalWords() && today?.minutes == 12 && today?.versions == 3, "statsFromVersions")
        check(stats?.progress.map(\.words) == [0, 9, book.totalWords()], "statsBookGrows")

        let timeline = book.timeline()
        report["timeline"] = timeline.map { "\($0.timeText)\($0.isFlashback ? " (Rückblende)" : "")" }
        check(timeline.count == 2 && timeline[0].time == StoryTime(year: 1998, month: 7, day: 14, minutes: 615), "timelineDates")
        check(timeline.last?.isFlashback == true && timeline.first?.place == "Steg", "timelineFlashback")

        // Both views as the Mac shows them, each in a window of its own.
        let statsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 900),
                                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        statsWindow.title = "Statistiktest"
        statsWindow.isReleasedWhenClosed = false
        let figures = WritingStatsBook(
            manifest: book.manifest, totalWords: book.totalWords(), wordCounts: [:], doneScenes: [],
            lastVersion: try? await book.git.log(limit: 1).first, unsavedMinutes: 0
        )
        statsWindow.contentView = NSHostingView(rootView: WritingStatsView(stats: stats, book: figures, device: "Mac", setGoal: { _ in }))
        statsWindow.center()
        statsWindow.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(800))
        if let folder = pictureFolder { await render(statsWindow, to: folder.appendingPathComponent("stats.png")) }
        statsWindow.close()

        let timelineWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        timelineWindow.title = "Zeitleistentest"
        timelineWindow.isReleasedWhenClosed = false
        timelineWindow.contentView = NSHostingView(rootView: NavigationStack {
            StoryTimelineView(load: { book.timeline() }, open: { _ in })
        })
        timelineWindow.center()
        timelineWindow.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(800))
        if let folder = pictureFolder { await render(timelineWindow, to: folder.appendingPathComponent("timeline.png")) }
        timelineWindow.close()
        return (report, failures)
    }
}
