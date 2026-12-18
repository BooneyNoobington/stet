import AppKit
import ZadurCore
import SwiftUI

/// macOS's spelling dictionaries for one open book. The book's own words and the wiki's names
/// count as right: they are this book's "ignored words" (a spell document of its own), so the
/// system-wide dictionary stays clean.
@MainActor
final class SpellingChecker {
    private let checker = NSSpellChecker.shared
    let tag = NSSpellChecker.uniqueSpellDocumentTag()
    private(set) var language: String

    init(language: String) {
        self.language = Self.dictionary(for: language)
    }

    func setLanguage(_ language: String) {
        self.language = Self.dictionary(for: language)
    }

    /// The installed dictionary for a book's language ("de" → "de", "de-AT" → "de_AT" or "de").
    static func dictionary(for language: String) -> String {
        SpellingRules.dictionary(for: language, available: NSSpellChecker.shared.availableLanguages)
    }

    /// Words that count as right. Names also in their parts and with genitive s ("Maras").
    func setAllowed(_ words: [String]) {
        checker.setIgnoredWords(Array(SpellingRules.allowedForms(of: words)), inSpellDocumentWithTag: tag)
    }

    /// Misspelled words with their UTF-16 ranges; comments (`{>>…<<}`, often from others) are left out.
    func misspellings(in text: String) -> [(range: NSRange, word: String)] {
        SpellingRules.misspellings(in: text) { start in
            checker.checkSpelling(of: text, startingAt: start, language: language, wrap: false,
                                  inSpellDocumentWithTag: tag, wordCount: nil)
        }
    }

    func isMisspelled(_ word: String) -> Bool { !misspellings(in: word).isEmpty }

    /// German books only: a known name with an English-style possessive (see `SpellingRules`).
    func apostropheHints(in text: String, names: Set<String>, allowed: Set<String>) -> [SpellingHint] {
        SpellingRules.apostropheHints(in: text, language: language, names: names, allowed: allowed)
    }

    func guesses(for word: String) -> [String] {
        checker.guesses(forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word,
                        language: language, inSpellDocumentWithTag: tag) ?? []
    }

    /// Into the user's macOS dictionary (all apps).
    func learn(_ word: String) {
        checker.learnWord(word)
    }

    func close() {
        checker.closeSpellDocument(withTag: tag)
    }
}

extension BookSession {
    // MARK: While writing

    /// Single words of wiki names and the book's words: the bases the apostrophe hint looks at.
    var spellingNames: Set<String> {
        SpellingRules.nameParts(wiki.flatMap(\.names) + (manifest.words ?? []))
    }

    /// Words the writer kept on purpose (book's list, "ignorieren").
    var keptWords: Set<String> { Set((manifest.words ?? []) + ignoredWords) }

    func hints(in text: String) -> [SpellingHint] {
        spelling?.apostropheHints(in: text, names: spellingNames, allowed: keptWords) ?? []
    }

    func refreshSpellingVocabulary() {
        guard let spelling else { return }
        spelling.setLanguage(manifest.language)
        spelling.setAllowed((manifest.words ?? []) + wiki.flatMap(\.names) + Array(ignoredWords))
        scheduleSpellCheck(after: .zero)
    }

    /// Checks the open scene a moment after typing stops (and right away after loading one).
    func scheduleSpellCheck(after delay: Duration = .milliseconds(700)) {
        spellCheckTask?.cancel()
        spellCheckTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.checkSpellingNow()
        }
    }

    @discardableResult
    func checkSpellingNow() async -> Int {
        guard let spelling, editor.isReady else { return 0 }
        guard editor.settings.checkSpelling, selectedSceneID != nil, let text = try? await editor.text() else {
            currentHints = []
            return await editor.setMisspellings([])
        }
        currentHints = hints(in: text)
        return await editor.setMisspellings(spelling.misspellings(in: text), hints: currentHints.map { ($0.range, $0.word) })
    }

    /// Right-click: suggestions for a misspelled word, then the wiki items.
    func menuItems(text: String, range: NSRange, wikiID: String?) -> [NSMenuItem] {
        let spellingItems = hintMenuItems(at: range) + spellingMenuItems(word: text, range: range)
        let wikiItems = contextMenuItems(text: text, wikiID: wikiID)
        let groups = [spellingItems, wikiItems, formatMenuItems(range: range)].filter { !$0.isEmpty }
        return groups.enumerated().flatMap { index, items in (index == 0 ? [] : [NSMenuItem.separator()]) + items }
    }

    func spellingMenuItems(word: String, range: NSRange) -> [NSMenuItem] {
        guard editor.settings.checkSpelling, let spelling, range.length > 0, !word.contains(where: \.isWhitespace),
              spelling.isMisspelled(word)
        else { return [] }
        var items: [NSMenuItem] = []
        let guesses = spelling.guesses(for: word).prefix(5)
        if guesses.isEmpty {
            items.append(NSMenuItem(title: "Keine Vorschläge", action: nil, keyEquivalent: ""))
        }
        let bold = NSFontManager.shared.convert(NSFont.menuFont(ofSize: 0), toHaveTrait: .boldFontMask)
        for guess in guesses {
            let item = ActionMenuItem(guess) { [weak self] in
                Task { await self?.replace(word, at: range, with: guess) }
            }
            item.attributedTitle = NSAttributedString(string: guess, attributes: [.font: bold])
            items.append(item)
        }
        items.append(.separator())
        items.append(ActionMenuItem("„\(word)“ für dieses Buch erlauben") { [weak self] in self?.allowWord(word) })
        items.append(ActionMenuItem("„\(word)“ ignorieren") { [weak self] in self?.ignoreWord(word) })
        return items
    }

    /// Right-click on "Gabriela's": the German form and why.
    func hintMenuItems(at range: NSRange) -> [NSMenuItem] {
        guard editor.settings.checkSpelling,
              let hint = currentHints.first(where: { NSLocationInRange(range.location, $0.range) || NSIntersectionRange($0.range, range).length > 0 })
        else { return [] }
        let bold = NSFontManager.shared.convert(NSFont.menuFont(ofSize: 0), toHaveTrait: .boldFontMask)
        let replace = ActionMenuItem(hint.suggestion) { [weak self] in
            Task { await self?.replace(hint.word, at: hint.range, with: hint.suggestion) }
        }
        replace.attributedTitle = NSAttributedString(string: hint.suggestion, attributes: [.font: bold])
        let why = NSMenuItem(title: hint.reason, action: nil, keyEquivalent: "")
        return [replace, why, .separator(), ActionMenuItem("„\(hint.word)“ so lassen") { [weak self] in self?.ignoreWord(hint.word) }]
    }

    /// Replaces a word in the open scene (one undoable edit), if it's still there.
    func replace(_ word: String, at range: NSRange, with replacement: String) async {
        guard let text = try? await editor.text(), NSMaxRange(range) <= (text as NSString).length,
              (text as NSString).substring(with: range) == word
        else { return }
        try? await editor.replaceRange(from: range.location, to: NSMaxRange(range), with: replacement)
    }

    // MARK: Word lists

    /// Into the book's word list: right in this book, on every Mac (it travels with the book).
    func allowWord(_ word: String) {
        changeStructure { try book.allowWord(word) }
        refreshSpellingVocabulary()
        dropFromReview(word)
    }

    /// Until the book is closed.
    func ignoreWord(_ word: String) {
        ignoredWords.insert(word)
        refreshSpellingVocabulary()
        dropFromReview(word)
    }

    /// Into macOS's dictionary (all apps on this Mac).
    func learnWord(_ word: String) {
        spelling?.learn(word)
        refreshSpellingVocabulary()
        dropFromReview(word)
    }

    func disallowWord(_ word: String) {
        changeStructure { try book.disallowWord(word) }
        refreshSpellingVocabulary()
    }

    private func dropFromReview(_ word: String) {
        spellingReview.drop(word) { spelling?.isMisspelled($0) ?? true }
    }

    // MARK: The whole book

    /// Every unknown word of the book, most frequent first.
    func reviewSpelling() async {
        guard let spelling, !isReviewingSpelling else { return }
        isReviewingSpelling = true
        defer { isReviewingSpelling = false }
        await persist()
        var scenes: [(id: String, text: String, finds: SpellingReview.Finds)] = []
        // The story and the book pages (dedication, afterword …), in the book's order.
        for id in manifest.textIDs {
            guard let body = try? book.readScene(id).body else { continue }
            scenes.append((id, body, spellingFinds(in: body, spelling)))
            await Task.yield()
        }
        spellingReview = SpellingReview(scenes)
        spellingReviewed = Date()
    }

    private func spellingFinds(in text: String, _ spelling: SpellingChecker) -> SpellingReview.Finds {
        .init(misspellings: spelling.misspellings(in: text), hints: hints(in: text))
    }

    /// Opens the scene in the main window and selects the word.
    func show(_ occurrence: SpellingIssue.Occurrence, of issue: SpellingIssue) async {
        AppModel.shared.openWindowAction?(id: "main")
        await select(occurrence.sceneID)
        guard let text = try? await editor.text(), NSMaxRange(occurrence.range) <= (text as NSString).length,
              (text as NSString).substring(with: occurrence.range) == issue.word
        else { return }
        await editor.select(from: occurrence.range.location, to: NSMaxRange(occurrence.range))
    }

    /// Replaces the word everywhere it is now, in the scenes it was found in. The open scene
    /// changes in the editor (one undoable edit), the others on disk (the previous text stays in
    /// the history).
    func replaceEverywhere(_ issue: SpellingIssue, with replacement: String) async {
        guard let spelling else { return }
        await persist()
        var replaced = 0
        for sceneID in manifest.textIDs where issue.sceneIDs.contains(sceneID) {
            let isOpen = sceneID == selectedSceneID
            var scene = try? book.readScene(sceneID)
            guard let text = isOpen ? try? await editor.text() : scene?.body else { continue }
            let ranges = spellingFinds(in: text, spelling).ranges(of: issue.word)
            let changed = SpellingReview.replacing(ranges, in: text, with: replacement)
            if !ranges.isEmpty {
                if isOpen {
                    guard (try? await editor.replaceRanges(ranges, with: replacement)) != nil else { continue }
                } else {
                    scene?.body = changed
                    guard let scene else { continue }
                    changeStructure { try book.writeScene(scene) }
                }
                replaced += ranges.count
            }
            spellingReview.update(sceneID, text: changed, finds: spellingFinds(in: changed, spelling))
        }
        await persist()
        showToast(Toast(message: SpellingIssue.replaced(issue.word, with: replacement, count: replaced)))
    }
}

// MARK: - The spelling window

struct SpellingWindow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if let session = model.session {
                SpellingList(session: session)
            } else {
                ContentUnavailableView("Kein Buch geöffnet", systemImage: "textformat.abc",
                                       description: Text("Die Rechtschreibung prüft Zadur für ein Buch. Öffne zuerst ein Buch."))
            }
        }
        .frame(minWidth: 640, minHeight: 440)
    }
}

private struct SpellingList: View {
    @ObservedObject var session: BookSession
    @State private var selection: String?

    var body: some View {
        NavigationSplitView {
            List(session.spellingIssues, selection: $selection) { issue in
                HStack {
                    Text(issue.word)
                    if issue.reason != nil {
                        Image(systemName: "info.circle").foregroundStyle(.secondary).help(issue.reason ?? "")
                    }
                    Spacer()
                    Text("\(issue.occurrences.count)×").foregroundStyle(.secondary).monospacedDigit()
                }
                .tag(issue.word)
            }
            .overlay {
                if session.spellingIssues.isEmpty {
                    if session.isReviewingSpelling {
                        ProgressView("Prüft das ganze Buch …")
                    } else {
                        ContentUnavailableView("Keine unbekannten Wörter", systemImage: "checkmark.circle",
                                               description: Text("Namen aus dem Wiki und die Wörter dieses Buchs gelten als richtig."))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .toolbar {
                Button {
                    Task { await session.reviewSpelling() }
                } label: {
                    Label("Neu prüfen", systemImage: "arrow.clockwise")
                }
                .help("Das ganze Buch neu prüfen")
                .disabled(session.isReviewingSpelling)
            }
        } detail: {
            if let issue = session.spellingIssues.first(where: { $0.word == selection }) {
                SpellingIssueDetail(session: session, issue: issue).id(issue.word)
            } else {
                ContentUnavailableView("Kein Wort ausgewählt", systemImage: "textformat.abc",
                                       description: Text("Links stehen alle Wörter, die das Wörterbuch nicht kennt – die häufigsten oben."))
            }
        }
        .navigationTitle("Rechtschreibung – \(session.manifest.title)")
        .task {
            if session.spellingReviewed == nil { await session.reviewSpelling() }
            if selection == nil { selection = session.spellingIssues.first?.word }
        }
        .onChange(of: session.spellingIssues) {
            if !session.spellingIssues.contains(where: { $0.word == selection }) { selection = session.spellingIssues.first?.word }
        }
    }
}

private struct SpellingIssueDetail: View {
    @ObservedObject var session: BookSession
    let issue: SpellingIssue
    @State private var guesses: [String] = []

    var body: some View {
        Form {
            Section {
                Text(issue.word).font(.title2)
                Text(issue.frequency)
                    .foregroundStyle(.secondary)
                if let reason = issue.reason {
                    Label(reason, systemImage: "info.circle").foregroundStyle(.secondary)
                }
            }
            Section("Vorschläge") {
                if guesses.isEmpty {
                    Text("Keine Vorschläge").foregroundStyle(.secondary)
                }
                ForEach(guesses, id: \.self) { guess in
                    HStack {
                        Text(guess)
                        Spacer()
                        Button(issue.occurrences.count == 1 ? "Ersetzen" : "Überall ersetzen") {
                            Task { await session.replaceEverywhere(issue, with: guess) }
                        }
                    }
                }
            }
            Section {
                HStack {
                    Button("Für dieses Buch erlauben") { session.allowWord(issue.word) }
                        .help("Gilt in diesem Buch als richtig – auf allen Macs, das Wort reist mit dem Buch.")
                    Button("Ignorieren") { session.ignoreWord(issue.word) }
                        .help("Bis das Buch geschlossen wird.")
                    Spacer()
                    Button("Ins macOS-Wörterbuch") { session.learnWord(issue.word) }
                        .help("Gilt dann in allen Programmen dieses Macs als richtig.")
                }
            } footer: {
                Text("Namen aus dem Wiki gelten automatisch als richtig, auch mit Genitiv-s.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Fundstellen") {
                ForEach(issue.occurrences) { occurrence in
                    Button {
                        Task { await session.show(occurrence, of: issue) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.titles[occurrence.sceneID] ?? occurrence.sceneID)
                                .font(.caption).foregroundStyle(.secondary)
                            Text(occurrence.excerpt.before) + Text(issue.word).bold().foregroundColor(.red) + Text(occurrence.excerpt.after)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if let suggestion = issue.suggestion {
                guesses = [suggestion]
            } else {
                guesses = Array((session.spelling?.guesses(for: issue.word) ?? []).prefix(6))
            }
        }
    }
}
