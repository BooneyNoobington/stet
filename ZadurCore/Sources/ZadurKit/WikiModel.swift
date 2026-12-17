import Foundation
import Yams

// The wiki's model and its folder, without git or Mac-only APIs: Zadur mobile compiles this file
// too. Taking the wiki along (ZIP files) stays in Wiki.swift.

/// A quick fact: "Datum: 14.3.1953", "Ort: [[Hafen]]".
public struct Fact: Equatable, Hashable, Identifiable {
    public var key: String
    public var value: String
    public var id: String { key }

    public init(_ key: String, _ value: String) {
        self.key = key
        self.value = value
    }

    /// The value without wiki-link brackets: "[[Hafen]]" → "Hafen".
    public var displayValue: String {
        value.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
    }

    /// The wiki title a value links to, if it's written as "[[Title]]".
    public var linkedTitle: String? {
        guard value.hasPrefix("[["), value.hasSuffix("]]"), value.count > 4 else { return nil }
        return String(value.dropFirst(2).dropLast(2))
    }
}

public enum WikiKind: String, CaseIterable, Identifiable {
    case character, place, term, note
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .character: "Figur"
        case .place: "Ort"
        case .term: "Begriff"
        case .note: "Notiz"
        }
    }
    public var plural: String {
        switch self {
        case .character: "Figuren"
        case .place: "Orte"
        case .term: "Begriffe"
        case .note: "Notizen"
        }
    }
}

/// A wiki entry in `wiki/<slug>.md`: front matter (title, kind, aliases, facts) and free text.
public struct WikiEntry: Identifiable, Equatable {
    public static let folder = "wiki"

    public let id: String
    public var title: String
    public var kind: WikiKind
    public var aliases: [String]
    public var facts: [Fact]
    public var body: String
    /// Words that look like this name (usually with genitive s) but mean someone else, e.g. for
    /// Andrea: "Andreas". They are not underlined or counted as this entry.
    public var notMeant: [String] = []
    /// Front-matter keys Zadur doesn't know (another program's): kept as they are.
    public var unknown: [Manifest.UnknownKey] = []
    static let knownKeys: Set<String> = ["title", "kind", "aliases", "facts", "notMeant"]

    public var path: String { "\(Self.folder)/\(id).md" }

    /// Title and aliases: the names the editor recognises.
    public var names: [String] {
        ([title] + aliases).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
    }

    /// First non-empty line of the text, without heading marks.
    public var summary: String {
        body.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces)) }
            .first { !$0.isEmpty } ?? ""
    }

    public init(id: String, title: String, kind: WikiKind = .character, aliases: [String] = [], facts: [Fact] = [],
                body: String = "", notMeant: [String] = []) {
        self.id = id
        self.title = title
        self.kind = kind
        self.aliases = aliases
        self.facts = facts
        self.body = body
        self.notMeant = notMeant
    }

    package static func parse(id: String, text: String) -> WikiEntry {
        guard let (_, yaml, body) = SceneFile.splitFrontMatter(text),
              let map = (try? Yams.compose(yaml: yaml))?.mapping
        else {
            // A plain Markdown file (e.g. imported notes): title from the file name.
            return WikiEntry(id: id, title: id, kind: .note, body: text)
        }
        var entry = WikiEntry(
            id: id,
            title: map["title"]?.string ?? id,
            kind: map["kind"]?.string.flatMap(WikiKind.init(rawValue:)) ?? .note,
            aliases: map["aliases"]?.sequence?.compactMap(\.string) ?? [],
            facts: map["facts"]?.mapping?.compactMap { pair in
                guard let key = pair.key.string, let value = pair.value.string else { return nil }
                return Fact(key, value)
            } ?? [],
            body: body,
            notMeant: map["notMeant"]?.sequence?.compactMap(\.string) ?? []
        )
        entry.unknown = map.compactMap { pair in
            guard let key = pair.key.string, !knownKeys.contains(key) else { return nil }
            return Manifest.UnknownKey(key: key, value: pair.value)
        }
        return entry
    }

    package func serialized() -> String {
        func str(_ s: String) -> Node { Node(s, Tag(.str), .doubleQuoted) }
        var pairs: [(Node, Node)] = [("title", str(title)), ("kind", Node(kind.rawValue))]
        let cleanAliases = aliases.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !cleanAliases.isEmpty { pairs.append(("aliases", Node(cleanAliases.map(str)))) }
        let cleanFacts = facts.filter { !$0.key.isEmpty && !$0.value.isEmpty }
        if !cleanFacts.isEmpty { pairs.append(("facts", Node(cleanFacts.map { (str($0.key), str($0.value)) }))) }
        let cleanNotMeant = notMeant.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !cleanNotMeant.isEmpty { pairs.append(("notMeant", Node(cleanNotMeant.map(str)))) }
        for extra in unknown { pairs.append((Node(extra.key), extra.value)) }
        return "---\n" + Manifest.emit(Node(pairs)) + "---\n" + body
    }
}

// MARK: - Recognising names in prose

/// Finds wiki names in prose: whole words only (Unicode letters), case-sensitive, longest name
/// first, and a German genitive "-s" counts ("Maras Sicht" → Mara).
public enum WikiMatcher {
    public struct Match: Equatable {
        public let range: NSRange
        public let name: String
    }

    /// The name, optionally with genitive s ("Maras"), English-style 's, or, for names ending in
    /// s, ß, x or z, the old genitive -ens ("Hansens", "Fritzens"). "Andreas'" matches as Andreas.
    public static let suffix = #"(?:s|’s|'s|(?<=[sßxzSXZ])ens)?"#

    public static func regex(for names: [String]) -> NSRegularExpression? {
        let unique = Array(Set(names)).sorted { $0.count > $1.count }
        guard !unique.isEmpty else { return nil }
        let alternatives = unique.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])("# + alternatives + ")" + suffix + #"(?![\p{L}\p{N}])"#)
    }

    /// `excluding`: the matched words to leave out (an entry's "not meant" words).
    public static func matches(in text: String, regex: NSRegularExpression, excluding: Set<String> = []) -> [Match] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            excluding.contains(ns.substring(with: $0.range)) ? nil : Match(range: $0.range, name: ns.substring(with: $0.range(at: 1)))
        }
    }
}

// MARK: - The wiki folder

/// A book's `wiki/` folder, read and written without git: shared by the Mac's `Book` and Zadur
/// mobile.
public struct WikiFolder {
    /// The book's folder.
    public let book: URL

    public init(book: URL) {
        self.book = book
    }

    private var url: URL { book.appendingPathComponent(WikiEntry.folder) }

    /// All entries, by kind and title.
    public func entries() -> [WikiEntry] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        let order = Dictionary(uniqueKeysWithValues: WikiKind.allCases.enumerated().map { ($1, $0) })
        return files.filter { $0.lowercased().hasSuffix(".md") }.compactMap { file -> WikiEntry? in
            guard let data = FileManager.default.contents(atPath: url.appendingPathComponent(file).path) else { return nil }
            return WikiEntry.parse(id: String(file.dropLast(3)), text: String(decoding: data, as: UTF8.self))
        }
        .sorted { (order[$0.kind]!, $0.title.lowercased()) < (order[$1.kind]!, $1.title.lowercased()) }
    }

    public func save(_ entry: WikiEntry) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let data = Data(entry.serialized().utf8)
        let target = book.appendingPathComponent(entry.path)
        if FileManager.default.contents(atPath: target.path) == data { return }
        try data.write(to: target, options: .atomic)
    }

    /// A new entry with a file name from its title (kept when the title changes later).
    /// File names are compared ignoring case: the Mac's file system does, too.
    @discardableResult
    public func create(title: String, kind: WikiKind) throws -> WikiEntry {
        let existing = Set(entries().map { $0.id.lowercased() })
        var id = Slug.make(title)
        var counter = 2
        while existing.contains(id.lowercased()) {
            id = "\(Slug.make(title))-\(counter)"
            counter += 1
        }
        let entry = WikiEntry(id: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind)
        try save(entry)
        return entry
    }

    public func delete(_ entry: WikiEntry) throws {
        try FileManager.default.removeItem(at: book.appendingPathComponent(entry.path))
    }

    /// The entry a name (title or alias) belongs to.
    public func entry(named name: String) -> WikiEntry? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries().first { $0.names.contains(wanted) }
    }

    /// Scenes (in reading order) where an entry's names occur, with how often. `text` gives a
    /// scene's prose.
    public func appearances(of entry: WikiEntry, in sceneIDs: [String], text: (String) -> String?) -> [(sceneID: String, count: Int)] {
        // All names at once, so a longer name of another entry wins ("Andreas" is Andreas,
        // not Andrea with genitive s, if both are in the wiki).
        let all = entries()
        guard let regex = WikiMatcher.regex(for: Array(Set(all.flatMap(\.names) + entry.names))) else { return [] }
        let names = Set(entry.names)
        let excluded = Set(entry.notMeant)
        return sceneIDs.compactMap { id in
            guard let body = text(id) else { return nil }
            let count = WikiMatcher.matches(in: TextStats.stripComments(body), regex: regex, excluding: excluded)
                .filter { names.contains($0.name) }.count
            return count > 0 ? (id, count) : nil
        }
    }

    /// Where an entry's name first occurs in a scene's prose (UTF-16, as the editor counts), for
    /// opening the scene there.
    public func firstMention(of entry: WikiEntry, in text: String) -> NSRange? {
        let names = Set(entry.names)
        guard let regex = WikiMatcher.regex(for: entries().flatMap(\.names) + entry.names) else { return nil }
        return WikiMatcher.matches(in: text, regex: regex, excluding: Set(entry.notMeant)).first { names.contains($0.name) }?.range
    }
}

// MARK: - Scene facts

extension SceneFile {
    /// Quick facts as editable values; empty values are not written.
    public var factList: [Fact] {
        get { facts.map { Fact($0.key, $0.value) } }
        set {
            let clean = newValue.filter { !$0.key.isEmpty && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            setFacts(clean.isEmpty ? nil : Node(clean.map { (Node($0.key, Tag(.str), .doubleQuoted), Node($0.value, Tag(.str), .doubleQuoted)) }))
        }
    }
}

extension Manifest {
    public static let defaultFactFields = ["Datum", "Uhrzeit", "Ort", "Perspektive"]

    /// The quick-fact fields every scene offers.
    public var sceneFactFields: [String] {
        get { factFields ?? Self.defaultFactFields }
        set { factFields = newValue == Self.defaultFactFields ? nil : newValue }
    }
}

// MARK: - Facts that scenes inherit (both apps, and the timeline)

extension Manifest {
    public func part(containingChapter chapterID: String) -> Part? {
        for node in structure {
            if case .part(let part) = node, part.chapters.contains(where: { $0.id == chapterID }) { return part }
        }
        return nil
    }

    public mutating func updatePart(_ id: String, _ change: (inout Part) -> Void) {
        structure = structure.map { node in
            guard case .part(var part) = node, part.id == id else { return node }
            change(&part)
            return .part(part)
        }
    }

    /// Part facts, overridden by chapter facts, overridden by the scene's own.
    public func effectiveFacts(ofScene sceneID: String, own: [Fact]) -> [Fact] {
        var facts: [Fact] = []
        func apply(_ layer: [Fact]) {
            for fact in layer where !fact.value.trimmingCharacters(in: .whitespaces).isEmpty {
                if let index = facts.firstIndex(where: { $0.key == fact.key }) { facts[index] = fact } else { facts.append(fact) }
            }
        }
        if let chapter = chapter(containing: sceneID) {
            if let part = part(containingChapter: chapter.id) { apply(part.facts) }
            apply(chapter.facts)
        }
        apply(own)
        return facts
    }

    /// The fields the book defines plus any extra ones this scene has, with the scene's own values.
    public func factRows(for scene: SceneFile) -> [Fact] {
        let values = Dictionary(scene.factList.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        var rows = sceneFactFields.map { Fact($0, values[$0] ?? "") }
        for fact in scene.factList where !sceneFactFields.contains(fact.key) { rows.append(fact) }
        return rows
    }

    /// What a scene gets from its chapter or part for this field (shown when its own is empty).
    public func inheritedFact(_ key: String, forScene sceneID: String) -> String? {
        effectiveFacts(ofScene: sceneID, own: []).first { $0.key == key }?.displayValue
    }

    /// Sets one of the scene's facts; the book's fields stay in the book's order, empty ones aren't written.
    public func setFact(_ key: String, to value: String, in scene: inout SceneFile) {
        var facts = scene.factList
        if let index = facts.firstIndex(where: { $0.key == key }) {
            facts[index].value = value
        } else {
            facts.append(Fact(key, value))
        }
        let order = sceneFactFields
        facts.sort { (order.firstIndex(of: $0.key) ?? .max) < (order.firstIndex(of: $1.key) ?? .max) }
        scene.factList = facts
    }
}

extension Fact {
    /// A chapter's or part's facts with one set; empty values are dropped.
    public static func setting(_ key: String, to value: String, in facts: [Fact]) -> [Fact] {
        var result = facts
        if let index = result.firstIndex(where: { $0.key == key }) { result[index].value = value } else { result.append(Fact(key, value)) }
        return result.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}
