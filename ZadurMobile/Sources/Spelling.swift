import SwiftUI
import UIKit
import ZadurKit

/// iOS's spelling dictionaries for one open book, with the Mac's rules (`SpellingRules`): the
/// book's words and the wiki's names count as right, comments aren't checked, and German books
/// get the apostrophe hint. Nothing goes into the system's dictionary.
@MainActor
final class SpellChecker {
    private let checker = UITextChecker()
    private(set) var language: String

    init(language: String) {
        self.language = Self.dictionary(for: language)
    }

    func setLanguage(_ language: String) {
        self.language = Self.dictionary(for: language)
    }

    /// The installed dictionary for a book's language ("de" → "de_DE").
    static func dictionary(for language: String) -> String {
        SpellingRules.dictionary(for: language, available: UITextChecker.availableLanguages)
    }

    /// False if iOS has no dictionary for the book's language: then nothing is marked.
    var hasDictionary: Bool { UITextChecker.availableLanguages.contains(language) }

    /// Right after the device starts, iOS may not have loaded its dictionaries yet, and every
    /// word counts as right until it has. A made-up word tells.
    var isReady: Bool {
        guard hasDictionary else { return false }
        let probe = "Qxzvbrtk"
        return checker.rangeOfMisspelledWord(in: probe, range: NSRange(location: 0, length: (probe as NSString).length),
                                             startingAt: 0, wrap: false, language: language).location != NSNotFound
    }

    /// Words that count as right. Names also in their parts and with genitive s ("Maras").
    func setAllowed(_ words: [String]) {
        checker.ignoredWords = Array(SpellingRules.allowedForms(of: words))
    }

    /// Misspelled words with their UTF-16 ranges; comments (`{>>…<<}`) are left out.
    func misspellings(in text: String) -> [(range: NSRange, word: String)] {
        guard hasDictionary else { return [] }
        let all = NSRange(location: 0, length: (text as NSString).length)
        return SpellingRules.misspellings(in: text) { start in
            checker.rangeOfMisspelledWord(in: text, range: all, startingAt: start, wrap: false, language: language)
        }
    }

    func isMisspelled(_ word: String) -> Bool { !misspellings(in: word).isEmpty }

    func guesses(for word: String) -> [String] {
        guard hasDictionary else { return [] }
        return checker.guesses(forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word,
                               language: language) ?? []
    }

    /// German books only: a known name with an English-style possessive (see `SpellingRules`).
    func apostropheHints(in text: String, names: Set<String>, allowed: Set<String>) -> [SpellingHint] {
        SpellingRules.apostropheHints(in: text, language: language, names: names, allowed: allowed)
    }
}

/// Above the keyboard, while the cursor is on a marked word: what a Mac's right-click on it
/// offers. Up to three suggestions to tap; the rest, and allowing or ignoring the word, in the menu.
struct SpellingRow: View {
    let editor: WebEditor
    let help: WebEditor.SpellingHelp

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if help.suggestions.isEmpty {
                        Text("Keine Vorschläge für „\(help.word)“")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                    }
                    ForEach(help.suggestions.prefix(3), id: \.self) { suggestion in
                        Button(suggestion) { editor.replaceMarked(help, with: suggestion) }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .lineLimit(1)
                            .accessibilityLabel("Durch „\(suggestion)“ ersetzen")
                    }
                }
                .padding(.horizontal, 8)
            }
            Menu {
                menuItems
            } label: {
                Label("Mehr zu „\(help.word)“", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 40)
            }
            .menuOrder(.fixed)  // as written, also when it opens upwards from the bar
            .padding(.trailing, 8)
        }
        .frame(height: 44)
    }

    @ViewBuilder private var menuItems: some View {
        if let reason = help.reason {
            Section(reason) {
                Button { editor.onIgnoreWord?(help.word) } label: {
                    Label("„\(help.word)“ so lassen", systemImage: "checkmark")
                    Text("Bis das Buch geschlossen wird")
                }
            }
        } else {
            if help.suggestions.count > 3 {
                Section("Weitere Vorschläge") {
                    ForEach(help.suggestions.dropFirst(3), id: \.self) { suggestion in
                        Button(suggestion) { editor.replaceMarked(help, with: suggestion) }
                    }
                }
            }
            Section("„\(help.word)“") {
                Button { editor.onAllowWord?(help.word) } label: {
                    Label("Für dieses Buch erlauben", systemImage: "checkmark.circle")
                    Text("Reist mit dem Buch, gilt auch auf dem Mac")
                }
                Button { editor.onIgnoreWord?(help.word) } label: {
                    Label("Ignorieren", systemImage: "eye.slash")
                    Text("Bis das Buch geschlossen wird")
                }
            }
        }
    }
}
