import Foundation
import ZadurCore

extension BookSession {
    /// The book's quotation marks: typed quotes become these, exports set them. Asks whether the
    /// marks already in the text should change too.
    func setQuoteStyle(_ style: QuoteStyle) {
        guard style != manifest.quoteStyle else { return }
        updateBook { $0.quotes = style }
        Task { await offerQuoteConversion(afterChange: true) }
    }

    /// Counts the marks that aren't in the book's style yet (straight ones from imported or
    /// pasted text, or another style) and asks before changing them.
    func offerQuoteConversion(afterChange: Bool = false) async {
        await persist()
        let style = manifest.quoteStyle
        var texts: [String] = []
        for id in textOrder {
            if let text = await sceneText(id) { texts.append(text) }
        }
        quoteConversion = QuoteConversion(style: style, texts: texts, afterChange: afterChange)
        if quoteConversion == nil, !afterChange {
            showToast(Toast(message: QuoteConversion.nothingToDo(style)))
        }
    }

    /// Turns every quotation mark in the book into the book's style. The state before is saved
    /// as a snapshot (each scene's history can bring it back); in the scene being shown, ⌘Z
    /// undoes it too.
    func convertQuotes() async {
        quoteConversion = nil
        let style = manifest.quoteStyle
        await persistAndSnapshot()
        var marks = 0
        var scenes = 0
        for id in textOrder {
            if id == selectedSceneID {
                guard let text = try? await editor.text() else { continue }
                let (converted, changes) = QuoteConversion.converted(text, to: style)
                guard changes > 0 else { continue }
                let selection = await editor.selection()
                try? await editor.replaceText(converted)
                await editor.select(from: selection.location, to: NSMaxRange(selection))
                marks += changes
                scenes += 1
            } else if var scene = try? book.readScene(id) {
                let (converted, changes) = QuoteConversion.converted(scene.body, to: style)
                guard changes > 0 else { continue }
                scene.body = converted
                do {
                    _ = try book.writeScene(scene)
                    marks += changes
                    scenes += 1
                } catch {
                    errorMessage = "Eine Szene konnte nicht geändert werden: \(error.localizedDescription)"
                }
            }
        }
        await persist()
        sceneFilesChanged()
        showToast(Toast(message: QuoteConversion.done(marks: marks, scenes: scenes)))
    }

    /// A scene's text: from the editor for the one being shown, else from its file.
    private func sceneText(_ id: String) async -> String? {
        if id == selectedSceneID, let text = try? await editor.text() { return text }
        return try? book.readScene(id).body
    }
}
