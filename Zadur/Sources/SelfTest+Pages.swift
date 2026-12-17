import AppKit
import ZadurCore

/// Part of `Zadur --selftest-typing`: book pages and rights (Crea §3.3, §3.4) in the open test
/// book. A dedication and an afterword are added from the menu's actions, stand above and below
/// the chapters, take typed text, are found by the search, don't count as the book's words and
/// aren't "Nicht zugeordnet"; a licence and a statement chosen in the inspector reach the file.
extension SelfTest {
    @MainActor
    static func pageChecks(session: BookSession, window: NSWindow) async -> (report: [String: Any], failures: [String]) {
        var report: [String: Any] = [:]
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) {
            report[name] = ok
            if !ok { failures.append(name) }
        }
        let wordsBefore = session.totalWords

        session.addPage(.dedication)
        try? await Task.sleep(for: .milliseconds(600))  // the new page opens in the editor
        let dedication = session.manifest.front.first?.sceneID
        check(dedication != nil && session.selectedSceneID == dedication, "pageAddedAndOpened")
        check(session.titles[dedication ?? ""] == "Widmung", "pageTitledForItsKind")
        try? await session.editor.replaceText("Für Lene, die den See kannte.")
        try? await Task.sleep(for: .milliseconds(300))
        await session.persist()
        check((try? session.book.readScene(dedication ?? "").body)?.contains("Für Lene") == true, "pageTakesText")
        check(session.totalWords == wordsBefore, "pageNotInBookWords")

        session.addPage(.afterword)
        try? await Task.sleep(for: .milliseconds(600))
        let afterword = session.manifest.back.first?.sceneID
        check(afterword != nil && session.manifest.page(afterword ?? "")?.pageKind == .afterword, "afterwordAtTheBack")
        check(session.unplacedSceneIDs.isEmpty, "pagesAreNotUnplaced")

        // The search goes through the pages too.
        let find = session.find
        await find.show()
        find.query = "Lene, die"
        await find.searchNow()
        check(find.matches.contains { $0.sceneID == dedication }, "findSearchesPages")
        await find.hide()

        // Rights, as the inspector sets them.
        session.updateBook {
            $0.license = "CC-BY-NC-4.0"
            $0.rights = "© 2026 Test"
        }
        let written = (try? String(contentsOf: session.book.url.appendingPathComponent(Manifest.fileName), encoding: .utf8)) ?? ""
        check(written.contains("license: CC-BY-NC-4.0") && written.contains("front:\n- page: dedication"), "rightsAndPagesWritten")

        await session.select(dedication)
        try? await Task.sleep(for: .milliseconds(500))
        if let folder = pictureFolder { await render(window, to: folder.appendingPathComponent("pages.png")) }

        // Gone again, so the later checks find the book as it was.
        for id in [dedication, afterword].compactMap({ $0 }) { await session.deleteScene(id) }
        session.updateBook { $0.license = nil; $0.rights = nil }
        check(session.manifest.front.isEmpty && session.manifest.back.isEmpty, "pagesDeleted")
        return (report, failures)
    }
}
