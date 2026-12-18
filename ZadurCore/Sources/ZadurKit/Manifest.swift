import Foundation
import Yams

/// `manuscript.yaml`: book metadata and structure (order of parts, chapters and scenes).
public struct Manifest: Equatable {
    public static let fileName = "manuscript.yaml"
    public static let currentFormat = 1

    public var format = Manifest.currentFormat
    public var title: String
    public var authors: [String]
    public var language: String
    /// The book's quotation marks, if chosen (nil: by language, see `quoteStyle`).
    public var quotes: QuoteStyle?
    public var year: Int?
    /// What others may do with the book: an SPDX license expression (`CC-BY-SA-4.0`). nil: no
    /// licence, all rights reserved (Crea §3.3).
    public var license: String?
    /// The copyright statement for the imprint, word for word; nil: "© year authors".
    public var rights: String?
    public var cover: String?
    public var epubCSS: String?
    /// The quick-fact fields of scenes (nil: the defaults).
    public var factFields: [String]?
    /// Words that are spelled right in this book (names, invented words …), for the spelling check.
    public var words: [String]?
    /// Words the book should reach (the writer's goal), if set.
    public var wordGoal: Int?
    /// Book pages before the story (dedication, motto, foreword …) and after it (Crea §3.4).
    public var front: [BookPage] = []
    public var structure: [StructureNode]
    public var back: [BookPage] = []
    /// Top-level keys Zadur doesn't know (written by a newer version); preserved as is.
    public var unknown: [UnknownKey] = []

    public init(title: String, authors: [String], language: String, year: Int? = nil, structure: [StructureNode] = []) {
        self.title = title
        self.authors = authors
        self.language = language
        self.year = year
        self.structure = structure
    }

    /// The quotation marks typing and exports use.
    public var quoteStyle: QuoteStyle { quotes ?? .standard(forLanguage: language) }

    public struct UnknownKey: Equatable {
        public var key: String
        public var value: Node

        public init(key: String, value: Node) {
            self.key = key
            self.value = value
        }
    }
}

/// A page of the book outside the story: a scene listed in `front` or `back` instead of a chapter.
public struct BookPage: Equatable, Identifiable {
    /// The kind as written; one Zadur doesn't know reads as `.page` and is kept as it is.
    public var kind: String
    public var sceneID: String
    public var id: String { sceneID }

    public init(_ kind: PageKind, sceneID: String) {
        self.kind = kind.rawValue
        self.sceneID = sceneID
    }

    init(kind: String, sceneID: String) {
        self.kind = kind
        self.sceneID = sceneID
    }

    public var pageKind: PageKind { PageKind(rawValue: kind) ?? .page }
}

public enum PageKind: String, CaseIterable, Identifiable {
    case dedication, epigraph, foreword, afterword, acknowledgements, page

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .dedication: "Widmung"
        case .epigraph: "Motto"
        case .foreword: "Vorwort"
        case .afterword: "Nachwort"
        case .acknowledgements: "Danksagung"
        case .page: "Weitere Seite"
        }
    }

    /// The page's title in a new book page, and its heading when the scene has none.
    public func title(language: String) -> String {
        guard language.lowercased().hasPrefix("en") else {
            return self == .page ? "Seite" : label
        }
        switch self {
        case .dedication: return "Dedication"
        case .epigraph: return "Epigraph"
        case .foreword: return "Foreword"
        case .afterword: return "Afterword"
        case .acknowledgements: return "Acknowledgements"
        case .page: return "Page"
        }
    }

    /// The SF Symbol in both apps' contents lists, where a scene has its status dot.
    public var symbol: String {
        switch self {
        case .dedication: "heart"
        case .epigraph: "quote.opening"
        case .foreword, .afterword: "text.alignleft"
        case .acknowledgements: "hands.sparkles"
        case .page: "doc.plaintext"
        }
    }

    /// What becomes of the page in the finished book.
    public var explanation: String {
        hasHeading
            ? "Steht mit dem Titel als Überschrift vor oder nach der Geschichte. Zählt nicht zu den Wörtern des Buchs."
            : "Steht ohne Überschrift auf einer eigenen Seite, im Buch auf einer rechten. Der Titel ist nur für das Inhaltsverzeichnis in Zadur."
    }

    /// Dedication and motto stand on a page of their own, without a heading.
    public var hasHeading: Bool { self != .dedication && self != .epigraph }

    /// Where a new page of this kind goes.
    public var belongsInFront: Bool { self == .dedication || self == .epigraph || self == .foreword }

    /// The usual order: dedication, motto, foreword … afterword, acknowledgements.
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

public enum StructureNode: Equatable {
    case chapter(Chapter)
    case part(Part)
}

public struct Chapter: Equatable, Identifiable {
    public var id: String
    public var title: String
    public var sceneIDs: [String]
    /// Quick facts for the whole chapter (e.g. "Datum: Juli 1998"); scenes inherit what they don't set.
    public var facts: [Fact]

    public init(id: String, title: String, sceneIDs: [String] = [], facts: [Fact] = []) {
        self.id = id
        self.title = title
        self.sceneIDs = sceneIDs
        self.facts = facts
    }
}

public struct Part: Equatable, Identifiable {
    public var id: String
    public var title: String
    public var chapters: [Chapter]
    /// Quick facts for the whole part; its chapters and scenes inherit them.
    public var facts: [Fact]

    public init(id: String, title: String, chapters: [Chapter] = [], facts: [Fact] = []) {
        self.id = id
        self.title = title
        self.chapters = chapters
        self.facts = facts
    }
}

public enum ManifestError: Error, LocalizedError {
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let detail): "manuscript.yaml ist ungültig: \(detail)"
        }
    }
}

// MARK: - Queries and edits

extension Manifest {
    /// All chapters in reading order, including those inside parts.
    public var chapters: [Chapter] {
        structure.flatMap { node -> [Chapter] in
            switch node {
            case .chapter(let chapter): [chapter]
            case .part(let part): part.chapters
            }
        }
    }

    /// All scene IDs in reading order.
    public var sceneIDs: [String] { chapters.flatMap(\.sceneIDs) }

    /// The scenes that are book pages, front first.
    public var pageSceneIDs: [String] { (front + back).map(\.sceneID) }

    public func page(_ sceneID: String) -> BookPage? {
        (front + back).first { $0.sceneID == sceneID }
    }

    /// Every text of the book in its order: the pages in front, the story, the pages at the back.
    public var textIDs: [String] { front.map(\.sceneID) + sceneIDs + back.map(\.sceneID) }

    /// Whether the book has this scene, in a chapter or as a book page.
    public func hasText(_ sceneID: String) -> Bool { page(sceneID) != nil || chapter(containing: sceneID) != nil }

    /// What the writer typed into a field for several names: "Erika Muster, Paul Beispiel".
    public static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public var allIDs: Set<String> {
        var ids = Set(sceneIDs).union(pageSceneIDs)
        for node in structure {
            switch node {
            case .chapter(let chapter): ids.insert(chapter.id)
            case .part(let part):
                ids.insert(part.id)
                part.chapters.forEach { ids.insert($0.id) }
            }
        }
        return ids
    }

    public func chapter(containing sceneID: String) -> Chapter? {
        chapters.first { $0.sceneIDs.contains(sceneID) }
    }

    public func chapter(withID id: String) -> Chapter? {
        chapters.first { $0.id == id }
    }

    /// Applies `change` to the chapter with `id`, wherever it lives.
    public mutating func updateChapter(_ id: String, _ change: (inout Chapter) -> Void) {
        for index in structure.indices {
            switch structure[index] {
            case .chapter(var chapter) where chapter.id == id:
                change(&chapter)
                structure[index] = .chapter(chapter)
                return
            case .part(var part):
                if let c = part.chapters.firstIndex(where: { $0.id == id }) {
                    change(&part.chapters[c])
                    structure[index] = .part(part)
                    return
                }
            default:
                continue
            }
        }
    }

    /// Removes a scene from whichever chapter holds it.
    /// Takes a scene out of its chapter, or out of the book pages.
    public mutating func removeScene(_ sceneID: String) {
        for chapter in chapters where chapter.sceneIDs.contains(sceneID) {
            updateChapter(chapter.id) { $0.sceneIDs.removeAll { $0 == sceneID } }
        }
        front.removeAll { $0.sceneID == sceneID }
        back.removeAll { $0.sceneID == sceneID }
    }

    // MARK: Book pages

    /// Adds a book page: in front or at the back as `kind` belongs, in the usual order.
    public mutating func insertPage(_ page: BookPage, inFront: Bool? = nil) {
        removeScene(page.sceneID)
        let front = inFront ?? page.pageKind.belongsInFront
        var list = front ? self.front : back
        let index = list.firstIndex { $0.pageKind.rank > page.pageKind.rank } ?? list.endIndex
        list.insert(page, at: index)
        if front { self.front = list } else { back = list }
    }

    /// Moves a page one place up or down (`offset` -1 or 1). Down from the front's last place it
    /// goes behind the story, up from the back's first place before it.
    public mutating func movePage(_ sceneID: String, by offset: Int) {
        if let i = front.firstIndex(where: { $0.sceneID == sceneID }) {
            let target = i + offset
            if target >= front.count { back.insert(front.remove(at: i), at: 0) }
            else if target >= 0 { front.swapAt(i, target) }
        } else if let i = back.firstIndex(where: { $0.sceneID == sceneID }) {
            let target = i + offset
            if target < 0 { front.append(back.remove(at: i)) }
            else if target < back.count { back.swapAt(i, target) }
        }
    }

    public mutating func setPageKind(_ kind: PageKind, of sceneID: String) {
        if let i = front.firstIndex(where: { $0.sceneID == sceneID }) { front[i].kind = kind.rawValue }
        if let i = back.firstIndex(where: { $0.sceneID == sceneID }) { back[i].kind = kind.rawValue }
    }

    /// Moves a scene into `chapterID` at `index` (clamped).
    public mutating func moveScene(_ sceneID: String, toChapter chapterID: String, at index: Int) {
        removeScene(sceneID)
        updateChapter(chapterID) { chapter in
            let clamped = max(0, min(index, chapter.sceneIDs.count))
            chapter.sceneIDs.insert(sceneID, at: clamped)
        }
    }

    /// Moves a top-level chapter or part up (-1) or down (+1).
    public mutating func moveStructureNode(containingChapter chapterID: String, by offset: Int) {
        if let index = structure.firstIndex(where: {
            if case .chapter(let c) = $0 { return c.id == chapterID }
            return false
        }) {
            let target = index + offset
            guard structure.indices.contains(target) else { return }
            structure.swapAt(index, target)
            return
        }
        // Inside a part: move within the part.
        for (p, node) in structure.enumerated() {
            guard case .part(var part) = node, let index = part.chapters.firstIndex(where: { $0.id == chapterID })
            else { continue }
            let target = index + offset
            guard part.chapters.indices.contains(target) else { return }
            part.chapters.swapAt(index, target)
            structure[p] = .part(part)
            return
        }
    }

    /// Inserts a chapter after `afterChapterID` (or at the end).
    public mutating func insertChapter(_ chapter: Chapter, after afterChapterID: String?) {
        guard let afterChapterID else {
            structure.append(.chapter(chapter))
            return
        }
        for (index, node) in structure.enumerated() {
            switch node {
            case .chapter(let c) where c.id == afterChapterID:
                structure.insert(.chapter(chapter), at: index + 1)
                return
            case .part(var part):
                if let c = part.chapters.firstIndex(where: { $0.id == afterChapterID }) {
                    part.chapters.insert(chapter, at: c + 1)
                    structure[index] = .part(part)
                    return
                }
            default:
                continue
            }
        }
        structure.append(.chapter(chapter))
    }

    /// Removes a chapter; its scenes move to the previous chapter (or the next one).
    public mutating func removeChapter(_ chapterID: String) {
        let all = chapters
        guard let index = all.firstIndex(where: { $0.id == chapterID }), all.count > 1 else { return }
        let orphans = all[index].sceneIDs
        let heir = index > 0 ? all[index - 1].id : all[index + 1].id
        structure = structure.compactMap { node in
            switch node {
            case .chapter(let c): return c.id == chapterID ? nil : node
            case .part(var part):
                part.chapters.removeAll { $0.id == chapterID }
                return .part(part)
            }
        }
        updateChapter(heir) { $0.sceneIDs.append(contentsOf: orphans) }
    }
}

// MARK: - New scenes and chapters (the Mac's and the phone's)

extension Manifest {
    /// An ID for a new scene: one the structure doesn't use, nor a scene file it doesn't mention.
    public func newSceneID(avoiding unplaced: [String]) -> String {
        ZadurID.make(avoiding: allIDs.union(unplaced))
    }

    public func newChapterID() -> String {
        ZadurID.make(prefix: "c", avoiding: allIDs)
    }

    /// What a new chapter is called: "Kapitel 4" in a book with three.
    public var newChapterTitle: String { "Kapitel \(chapters.count + 1)" }

    /// Puts a new scene into `chapterID`, after `afterSceneID` (or at the end).
    public mutating func insertScene(_ sceneID: String, inChapter chapterID: String, after afterSceneID: String?) {
        let index = chapter(withID: chapterID)?.sceneIDs.firstIndex { $0 == afterSceneID }.map { $0 + 1 }
        moveScene(sceneID, toChapter: chapterID, at: index ?? .max)
    }
}

// MARK: - A new book

extension Manifest {
    /// A book's `.gitignore`: what stays on each device (`Book.localFolder`).
    public static let gitignore = "# Per-device state (cursor, window, display settings)\n.local/\n.DS_Store\n"

    /// What a new book starts with: one chapter with one empty scene, and the message of its
    /// first version. Zadur mobile, which can't use `Book.create`, starts books with it too.
    public static func newBook(title: String, author: String, language: String = "de") -> (manifest: Manifest, scene: SceneFile, message: String) {
        let scene = SceneFile(id: ZadurID.make())
        let chapter = Chapter(id: ZadurID.make(prefix: "c"), title: "Kapitel 1", sceneIDs: [scene.id])
        let manifest = Manifest(
            title: title,
            authors: author.isEmpty ? [] : [author],
            language: language,
            year: Calendar.current.component(.year, from: Date()),
            structure: [.chapter(chapter)]
        )
        return (manifest, scene, "Neues Buch „\(title)“ angelegt\n\nCrea-Words: 0\n")
    }
}

// MARK: - Spelling word list

extension Manifest {
    /// Alphabetical, ignoring case and accents; no duplicates.
    static func sortedWords(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }
            .sorted { $0.compare($1, options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de")) == .orderedAscending }
    }
}

// MARK: - YAML

extension Manifest {
    public static func parse(_ yaml: String) throws -> Manifest {
        guard let root = try Yams.compose(yaml: yaml), let map = root.mapping else {
            throw ManifestError.invalid("kein YAML-Objekt")
        }
        guard let title = map["title"]?.string else { throw ManifestError.invalid("'title' fehlt") }

        var manifest = Manifest(
            title: title,
            authors: Self.stringList(map["authors"] ?? map["author"]),
            language: map["language"]?.string ?? "de",
            year: map["year"]?.int
        )
        manifest.format = map["format"]?.int ?? Manifest.currentFormat
        manifest.quotes = map["quotes"]?.string.flatMap(QuoteStyle.init(rawValue:))
        manifest.cover = map["cover"]?.string
        manifest.epubCSS = map["epubCSS"]?.string
        manifest.factFields = map["factFields"]?.sequence?.compactMap(\.string)
        manifest.words = map["words"]?.sequence?.compactMap(\.string)
        manifest.wordGoal = map["wordGoal"]?.int
        manifest.license = map["license"]?.string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        manifest.rights = map["rights"]?.string
        manifest.structure = try (map["structure"]?.sequence ?? []).map(Self.parseNode)
        manifest.front = Self.parsePages(map["front"])
        manifest.back = Self.parsePages(map["back"])
        // A scene is in one place only: a chapter wins over a book page, the front over the back.
        let story = Set(manifest.sceneIDs)
        manifest.front = manifest.front.filter { !story.contains($0.sceneID) }
        let inFront = Set(manifest.front.map(\.sceneID))
        manifest.back = manifest.back.filter { !story.contains($0.sceneID) && !inFront.contains($0.sceneID) }

        let known: Set<String> = ["format", "title", "authors", "author", "language", "quotes", "year", "license", "rights", "cover", "epubCSS", "factFields", "words", "wordGoal", "front", "structure", "back"]
        for (key, value) in map {
            if let name = key.string, !known.contains(name) {
                manifest.unknown.append(UnknownKey(key: name, value: value))
            }
        }
        return manifest
    }

    private static func parsePages(_ node: Node?) -> [BookPage] {
        var seen = Set<String>()
        return (node?.sequence ?? []).compactMap { entry in
            guard let map = entry.mapping, let id = map["scene"]?.string, seen.insert(id).inserted else { return nil }
            return BookPage(kind: map["page"]?.string ?? PageKind.page.rawValue, sceneID: id)
        }
    }

    private static func stringList(_ node: Node?) -> [String] {
        if let single = node?.string { return [single] }
        return node?.sequence?.compactMap(\.string) ?? []
    }

    private static func parseNode(_ node: Node) throws -> StructureNode {
        guard let map = node.mapping else { throw ManifestError.invalid("Strukturelement ist kein Objekt") }
        if let title = map["part"]?.string {
            let chapters = try (map["chapters"]?.sequence ?? []).map { node -> Chapter in
                guard case .chapter(let chapter) = try parseNode(node) else {
                    throw ManifestError.invalid("Teil '\(title)' enthält etwas anderes als Kapitel")
                }
                return chapter
            }
            return .part(Part(id: map["id"]?.string ?? ZadurID.make(prefix: "p"), title: title, chapters: chapters, facts: parseFacts(map["facts"])))
        }
        if let title = map["chapter"]?.string {
            let scenes = map["scenes"]?.sequence?.compactMap(\.string) ?? []
            return .chapter(Chapter(id: map["id"]?.string ?? ZadurID.make(prefix: "c"), title: title, sceneIDs: scenes, facts: parseFacts(map["facts"])))
        }
        throw ManifestError.invalid("Strukturelement ohne 'chapter' oder 'part'")
    }

    public func yaml() -> String {
        var pairs: [(Node, Node)] = [
            ("format", Node(String(format))),
            ("title", Node(title)),
            ("authors", Node(authors.map { Node($0) })),
            ("language", Node(language)),
        ]
        if let quotes { pairs.append(("quotes", Node(quotes.rawValue))) }
        if let year { pairs.append(("year", Node(String(year)))) }
        if let license { pairs.append(("license", Node(license))) }
        if let rights { pairs.append(("rights", Node(rights, Tag(.str), rights.contains("\n") ? .literal : .doubleQuoted))) }
        if let cover { pairs.append(("cover", Node(cover))) }
        if let epubCSS { pairs.append(("epubCSS", Node(epubCSS))) }
        if let factFields { pairs.append(("factFields", Node(factFields.map { Node($0) }))) }
        if let wordGoal { pairs.append(("wordGoal", Node(String(wordGoal)))) }
        if let words, !words.isEmpty { pairs.append(("words", Node(words.map { Node($0, Tag(.str), .doubleQuoted) }))) }
        if !front.isEmpty { pairs.append(("front", Node(front.map(Self.node)))) }
        pairs.append(("structure", Node(structure.map(Self.node))))
        if !back.isEmpty { pairs.append(("back", Node(back.map(Self.node)))) }
        for extra in unknown { pairs.append((Node(extra.key), extra.value)) }
        return Self.emit(Node(pairs))
    }

    private static func node(_ page: BookPage) -> Node {
        mapping([("page", Node(page.kind)), ("scene", Node(page.sceneID))])
    }

    private static func node(_ structureNode: StructureNode) -> Node {
        switch structureNode {
        case .chapter(let chapter):
            var pairs: [(String, Node)] = [("chapter", Node(chapter.title)), ("id", Node(chapter.id))]
            if let facts = factsNode(chapter.facts) { pairs.append(("facts", facts)) }
            pairs.append(("scenes", Node(chapter.sceneIDs.map { Node($0) })))
            return mapping(pairs)
        case .part(let part):
            var pairs: [(String, Node)] = [("part", Node(part.title)), ("id", Node(part.id))]
            if let facts = factsNode(part.facts) { pairs.append(("facts", facts)) }
            pairs.append(("chapters", Node(part.chapters.map { node(.chapter($0)) })))
            return mapping(pairs)
        }
    }

    private static func parseFacts(_ node: Node?) -> [Fact] {
        node?.mapping?.compactMap { pair in
            guard let key = pair.key.string, let value = pair.value.string else { return nil }
            return Fact(key, value)
        } ?? []
    }

    private static func factsNode(_ facts: [Fact]) -> Node? {
        let clean = facts.filter { !$0.key.isEmpty && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !clean.isEmpty else { return nil }
        return Node(clean.map { (Node($0.key, Tag(.str), .doubleQuoted), Node($0.value, Tag(.str), .doubleQuoted)) })
    }

    package static func mapping(_ pairs: [(String, Node)]) -> Node {
        Node(pairs.map { (Node($0.0), $0.1) })
    }

    /// Block style, unlimited line width, real umlauts.
    package static func emit(_ node: Node) -> String {
        (try? Yams.serialize(node: node, width: -1, allowUnicode: true, sequenceStyle: .block, mappingStyle: .block)) ?? ""
    }
}
