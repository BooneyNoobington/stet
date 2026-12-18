import SwiftUI
import ZadurKit

// The list of every unknown word in the book, like the Mac's spelling window (shared:
// `SpellingReview`), with iOS's dictionaries.

extension AppModel {
    enum SpellingReviewState: Equatable {
        /// The share of the book that's done.
        case checking(Double)
        /// iOS loads its dictionaries, just after the device was switched on.
        case waiting
        /// iOS has none for the book's language.
        case noDictionary
        case done
    }

    private var hintNames: Set<String> {
        SpellingRules.nameParts(wiki.flatMap(\.names) + (book?.manifest.words ?? []))
    }

    private func spellingFinds(in text: String, _ spelling: SpellChecker) -> SpellingReview.Finds {
        .init(misspellings: spelling.misspellings(in: text),
              hints: spelling.apostropheHints(in: text, names: hintNames, allowed: Set((book?.manifest.words ?? []) + ignoredWords)))
    }

    /// Checks every scene and book page. Ends early when the task is cancelled (the list closed).
    func reviewSpelling() async {
        guard let book, let spelling else { return }
        guard spelling.hasDictionary else {
            spellingReviewState = .noDictionary
            return
        }
        while !spelling.isReady {
            spellingReviewState = .waiting
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
        }
        spellingReviewState = .checking(0)
        let texts = await texts()
        var scenes: [(id: String, text: String, finds: SpellingReview.Finds)] = []
        for (index, scene) in texts.enumerated() {
            scenes.append((scene.id, scene.text, spellingFinds(in: scene.text, spelling)))
            spellingReviewState = .checking(Double(index + 1) / Double(texts.count))
            await Task.yield()  // the list stays alive meanwhile
            if Task.isCancelled || self.book?.url != book.url { return }
        }
        spellingReview = SpellingReview(scenes)
        spellingReviewState = .done
    }

    func suggestions(for issue: SpellingIssue) -> [String] {
        if let suggestion = issue.suggestion { return [suggestion] }
        return Array((spelling?.guesses(for: issue.word) ?? []).prefix(6))
    }

    /// The word counts as right now: out of the list, with what follows from it (a genitive).
    func dropFromSpellingReview(_ word: String) {
        spellingReview.drop(word) { spelling?.isMisspelled($0) ?? true }
    }

    /// Replaces the word everywhere it is now, in the scenes it was found in, after a snapshot.
    func replaceEverywhere(_ issue: SpellingIssue, with replacement: String) async {
        guard let spelling else { return }
        var changed: [(id: String, text: String)] = []
        let result = await changeEveryText { id, text in
            guard issue.sceneIDs.contains(id) else { return (text, 0) }
            let ranges = spellingFinds(in: text, spelling).ranges(of: issue.word)
            let new = SpellingReview.replacing(ranges, in: text, with: replacement)
            changed.append((id, new))
            return (new, ranges.count)
        }
        guard let result else { return }
        // Read again rather than trusted: a scene that couldn't be written still has the word.
        for (id, text) in changed {
            let now = (try? book?.readScene(id).body) ?? text
            spellingReview.update(id, text: now, finds: spellingFinds(in: now, spelling))
        }
        say(SpellingIssue.replaced(issue.word, with: replacement, count: result.places))
    }
}

/// "Rechtschreibung": the words, most frequent first; a tap shows what can be done about one.
struct SpellingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            list
                .navigationTitle("Rechtschreibung")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                }
                .navigationDestination(for: String.self) { word in
                    SpellingIssueDetail(word: word) { dismiss() }
                }
        }
        .task { await model.reviewSpelling() }
    }

    @ViewBuilder private var list: some View {
        switch model.spellingReviewState {
        case .checking(let share):
            ProgressView(value: share) { Text("Prüft das ganze Buch …") }.padding(40)
        case .waiting:
            ProgressView("iOS lädt seine Wörterbücher …")
        case .noDictionary:
            ContentUnavailableView("Kein Wörterbuch", systemImage: "character.book.closed",
                                   description: Text("iOS hat für die Sprache dieses Buchs kein Wörterbuch. Die Sprache steht in den Buch-Details."))
        case .done where model.spellingReview.issues.isEmpty:
            ContentUnavailableView("Keine unbekannten Wörter", systemImage: "checkmark.circle",
                                   description: Text("Namen aus dem Wiki und die Wörter dieses Buchs gelten als richtig."))
        case .done:
            List {
                Section {
                    ForEach(model.spellingReview.issues) { issue in
                        NavigationLink(value: issue.word) {
                            LabeledContent(issue.word, value: "\(issue.occurrences.count)×").monospacedDigit()
                        }
                        .swipeActions {
                            Button("Ignorieren") { model.ignoreWord(issue.word) }
                            Button("Erlauben") { model.allowWord(issue.word) }.tint(.green)
                        }
                    }
                } header: {
                    Text(model.spellingReview.issues.count == 1 ? "1 unbekanntes Wort" : "\(model.spellingReview.issues.count.formatted()) unbekannte Wörter")
                } footer: {
                    Text("Wörter, die das Wörterbuch nicht kennt, die häufigsten oben. Namen aus dem Wiki gelten automatisch als richtig, auch mit Genitiv-s.")
                }
            }
        }
    }
}

private struct SpellingIssueDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let word: String
    /// Closes the whole sheet, to show a passage in the text.
    let close: () -> Void
    @State private var suggestions: [String]?

    private var issue: SpellingIssue? { model.spellingReview.issues.first { $0.word == word } }

    var body: some View {
        Group {
            if let issue { form(issue) } else { Color.clear }
        }
        .navigationTitle(word)
        .onChange(of: issue == nil) { _, gone in if gone { dismiss() } }  // nothing left of it
        .task { if let issue { suggestions = model.suggestions(for: issue) } }
    }

    private func form(_ issue: SpellingIssue) -> some View {
        Form {
            Section {
                ForEach(suggestions ?? [], id: \.self) { suggestion in
                    Button {
                        Task { await model.replaceEverywhere(issue, with: suggestion) }
                    } label: {
                        LabeledContent(suggestion) {
                            Text(issue.occurrences.count == 1 ? "Ersetzen" : "Überall ersetzen").foregroundStyle(.tint)
                        }
                    }
                    .foregroundStyle(.primary)
                    .disabled(model.busy)
                }
                if suggestions?.isEmpty == true { Text("Keine Vorschläge").foregroundStyle(.secondary) }
            } header: {
                Text("Vorschläge")
            } footer: {
                if let reason = issue.reason { Text(reason) }
            }
            Section {
                Button { model.allowWord(word) } label: { action("Für dieses Buch erlauben", "Reist mit dem Buch, gilt auch auf dem Mac", "checkmark.circle") }
                Button { model.ignoreWord(word) } label: { action("Ignorieren", "Bis das Buch geschlossen wird", "eye.slash") }
            }
            Section(issue.frequency) {
                ForEach(issue.occurrences) { occurrence in
                    Button {
                        close()
                        model.show(occurrence.range, in: occurrence.sceneID)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.contents.title(of: occurrence.sceneID)).font(.caption).foregroundStyle(.secondary)
                            Text(occurrence.excerpt.before) + Text(word).bold().foregroundColor(.red) + Text(occurrence.excerpt.after)
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                    .accessibilityHint("Zeigt die Stelle im Text")
                }
            }
        }
    }

    private func action(_ title: String, _ explanation: String, _ symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(explanation).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
    }
}
