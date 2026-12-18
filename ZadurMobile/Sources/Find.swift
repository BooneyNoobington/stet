import SwiftUI
import ZadurKit

/// Find and replace in the whole book, with the Mac's rules (`BookSearch`): finding ignores
/// case; while replacing is on, only exact matches count. The search field is in the contents
/// list, which then shows every passage found; over the text, a bar steps from one to the next.
@MainActor @Observable
final class BookFind {
    /// The search field is in use.
    var isPresented = false
    var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    var showsReplace = false { didSet { if showsReplace != oldValue { scheduleSearch(after: .zero) } } }
    var replacement = ""
    private(set) var found = BookSearch()
    private(set) var current: Int?

    /// The texts searched, for the words around each passage.
    @ObservationIgnored private var texts: [String: NSString] = [:]
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The current match is in a scene that is still opening: shown once it's there.
    @ObservationIgnored private var revealsCurrent = false

    var isActive: Bool { !query.isEmpty }
    var status: String { isActive ? found.status(current: current) : "" }

    // MARK: Searching

    private func scheduleSearch(after delay: Duration = .milliseconds(150)) {
        task?.cancel()
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.search()
        }
    }

    /// The text changed while typing, or the book was read again: the matches follow.
    func textChanged() {
        if isActive { scheduleSearch(after: .milliseconds(300)) }
    }

    /// Searches every scene and book page; the current match becomes the open scene's first one
    /// at or after `cursor` (by default, where the cursor is).
    func search(from cursor: Int? = nil) async {
        guard let model else { return }
        guard isActive else {
            found = BookSearch()
            current = nil
            texts = [:]
            await model.editor.setSearchMatches([], current: nil)
            return
        }
        let query = query, caseSensitive = showsReplace
        let all = await model.texts()
        let start: Int
        if let cursor { start = cursor } else { start = await model.editor.selection().location }
        guard query == self.query, caseSensitive == showsReplace else { return }  // typed on meanwhile
        texts = Dictionary(all.map { ($0.id, $0.text as NSString) }, uniquingKeysWith: { first, _ in first })
        found = BookSearch(query, caseSensitive: caseSensitive, in: all)
        current = found.index(in: model.selectedSceneID, from: start)
        await highlight()
    }

    func finish() {
        isPresented = false
        showsReplace = false
        query = ""
        scheduleSearch(after: .zero)
    }

    /// The words around a match; nil if the text has changed since.
    func excerpt(of match: BookSearch.Match) -> (TextExcerpt, match: String)? {
        guard let text = texts[match.sceneID], NSMaxRange(match.range) <= text.length else { return nil }
        return (TextExcerpt(around: match.range, in: text, reach: 45), text.substring(with: match.range))
    }

    // MARK: Moving

    /// Return in the search field: the match at the cursor, or the next scene's.
    func submit() async {
        await search()
        if let current { await go(to: current) } else { await step(forward: true) }
    }

    func step(forward: Bool) async {
        guard let index = found.index(after: current, in: model?.selectedSceneID, forward: forward) else { return }
        await go(to: index)
    }

    /// Opens the match's scene, if it isn't open, and shows it.
    func go(to index: Int) async {
        guard let model, found.matches.indices.contains(index) else { return }
        let match = found.matches[index]
        guard model.book?.hasText(match.sceneID) == true else { return await search() }  // deleted meanwhile
        current = index
        if model.selectedSceneID == match.sceneID, model.editorSceneID == match.sceneID {
            await highlight()
            await model.editor.reveal(match.range)
        } else {
            revealsCurrent = true
            model.selectedSceneID = match.sceneID  // once it's in the editor: `sceneShown`
        }
    }

    /// A scene is in the editor now: its matches get highlighted.
    func sceneShown(_ id: String) async {
        guard isActive else { return }
        if current.map({ found.matches[$0].sceneID }) != id { current = found.index(in: id, from: 0) }
        await highlight()
        if revealsCurrent, let current { await model?.editor.reveal(found.matches[current].range) }
        revealsCurrent = false
    }

    private func highlight() async {
        guard let model else { return }
        let here = found.indices(in: model.editorSceneID)
        await model.editor.setSearchMatches(here.map { found.matches[$0].range }, current: current.flatMap { here.firstIndex(of: $0) })
    }

    // MARK: Replacing

    var canReplaceCurrent: Bool {
        guard let model, let current, showsReplace, !model.changingFiles else { return false }
        return found.matches[current].sceneID == model.editorSceneID
    }

    /// Replaces the current match (an edit that can be undone) and shows the next one.
    func replaceCurrent() async {
        guard let model, let current, canReplaceCurrent else { return }
        let match = found.matches[current]
        guard texts[match.sceneID] as String? == (try? await model.editor.text()) else { return await search() }  // typed meanwhile
        do {
            try await model.editor.replaceRange(from: match.range.location, to: NSMaxRange(match.range), with: replacement)
        } catch {
            model.say(error.localizedDescription, problem: true)
        }
        // Go on after the new text (it may contain the search text itself).
        await search(from: match.range.location + (replacement as NSString).length)
        if let next = self.current { await model.editor.reveal(found.matches[next].range) }
    }

    /// Replaces every exact match in the book, after a snapshot.
    func replaceAll() async {
        guard let model, showsReplace, isActive else { return }
        let query = query, replacement = replacement
        guard let result = await model.changeEveryText({ TextSearch.replacingAll(query, with: replacement, in: $1) }) else { return }
        model.say(BookSearch.replaced(result.places, scenes: result.scenes))
        await search()
    }
}

// MARK: - In the contents list

/// Every passage found, by scene, in place of the chapters while the search field has text.
struct FindResults: View {
    @Environment(AppModel.self) private var model
    /// Longer lists help nobody, and drawing them takes time.
    private static let most = 300

    /// With its match, not only its number: SwiftUI may draw a row once more after the search
    /// found something else (or nothing).
    private struct Row: Identifiable {
        let id: Int
        let match: BookSearch.Match
    }

    private struct Group: Identifiable {
        let id: String
        var rows: [Row]
    }

    private var groups: [Group] {
        var result: [Group] = []
        for (index, match) in model.find.found.matches.prefix(Self.most).enumerated() {
            let row = Row(id: index, match: match)
            if result.last?.id == match.sceneID { result[result.count - 1].rows.append(row) } else { result.append(Group(id: match.sceneID, rows: [row])) }
        }
        return result
    }

    var body: some View {
        let find = model.find
        if find.found.matches.isEmpty {
            Text(find.status).foregroundStyle(.secondary)
        }
        ForEach(groups) { group in
            Section(model.contents.title(of: group.id)) {
                ForEach(group.rows) { row in
                    Button { Task { await find.go(to: row.id) } } label: { excerpt(of: row.match) }
                        .listRowBackground(RoundedRectangle(cornerRadius: 14).fill(row.id == find.current ? Color.accentColor.opacity(0.15) : .clear))
                        .accessibilityAddTraits(row.id == find.current ? .isSelected : [])
                }
            }
        }
        if find.found.matches.count > Self.most {
            Text("Hier stehen die ersten \(Self.most) von \(find.found.matches.count.formatted()) Stellen. Über dem Text gehen die Pfeile durch alle.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func excerpt(of match: BookSearch.Match) -> some View {
        if let (excerpt, match) = model.find.excerpt(of: match) {
            (Text(excerpt.before) + Text(match).bold().foregroundColor(.accentColor) + Text(excerpt.after))
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Over the text

/// While a search is on: which match this is, the way to the next one, and replacing.
struct FindBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsReplaceAll = false

    var body: some View {
        @Bindable var find = model.find
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("„\(find.query)“").lineLimit(1)
                    Text(find.status)
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(find.found.matches.isEmpty ? Color.red : Color.secondary)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Group {
                    Button { Task { await find.step(forward: false) } } label: { Label("Vorheriger Treffer", systemImage: "chevron.left") }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                    Button { Task { await find.step(forward: true) } } label: { Label("Nächster Treffer", systemImage: "chevron.right") }
                        .keyboardShortcut("g")
                }
                .labelStyle(.iconOnly)
                .disabled(find.found.matches.isEmpty)
                Toggle("Ersetzen", isOn: $find.showsReplace).toggleStyle(.button)
                Button("Fertig") { find.finish() }.fontWeight(.semibold)
            }
            if find.showsReplace {
                HStack(spacing: 10) {
                    TextField("Ersetzen durch", text: $find.replacement)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .onSubmit { Task { await find.replaceCurrent() } }
                    Button("Ersetzen") { Task { await find.replaceCurrent() } }
                        .disabled(!find.canReplaceCurrent)
                    Button("Alle …") { confirmsReplaceAll = true }
                        .disabled(find.found.matches.isEmpty || model.busy)
                        .accessibilityLabel("Alle ersetzen")
                }
                Text("Nur genau so Geschriebenes, mit Groß- und Kleinschreibung.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .alert(find.found.replaceAllQuestion(with: find.replacement), isPresented: $confirmsReplaceAll) {
            Button(find.replacement.isEmpty ? "Alle löschen" : "Alle ersetzen", role: find.replacement.isEmpty ? .destructive : nil) {
                Task { await find.replaceAll() }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(BookSearch.replaceAllExplanation)
        }
    }
}
