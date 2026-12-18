import Foundation

// The rules for merging two versions of a book, and the questions they leave for the writer. No
// git in here: Zadur mobile, which has git as a library, compiles this file too. How a merge runs
// on the Mac is in Adoption.swift.

// MARK: - Three-way merge of the book structure

extension Manifest {
    /// Merges two edited versions of a manifest against their common ancestor, the way a writer
    /// would expect: each side's additions, removals, moves and renames are kept. Where both
    /// sides changed the same field, the main version (`ours`) wins.
    public static func merge(base: Manifest?, ours: Manifest, theirs: Manifest) -> Manifest {
        // Without a common ancestor (both sides created the file, e.g. two imported branches),
        // assume only what both share was there before: nothing gets lost.
        let base = base ?? commonPart(ours, theirs)
        func pick<T: Equatable>(_ b: T, _ o: T, _ t: T) -> T { o == b ? t : o }

        var result = ours
        result.format = max(ours.format, theirs.format)
        result.title = pick(base.title, ours.title, theirs.title)
        result.authors = pick(base.authors, ours.authors, theirs.authors)
        result.language = pick(base.language, ours.language, theirs.language)
        result.quotes = pick(base.quotes, ours.quotes, theirs.quotes)
        result.year = pick(base.year, ours.year, theirs.year)
        result.license = pick(base.license, ours.license, theirs.license)
        result.rights = pick(base.rights, ours.rights, theirs.rights)
        result.cover = pick(base.cover, ours.cover, theirs.cover)
        result.epubCSS = pick(base.epubCSS, ours.epubCSS, theirs.epubCSS)
        result.factFields = pick(base.factFields, ours.factFields, theirs.factFields)
        result.wordGoal = pick(base.wordGoal, ours.wordGoal, theirs.wordGoal)
        // Both sides' new words are kept (and both sides' removals).
        let mergedWords = mergeList(base: base.words ?? [], ours: ours.words ?? [], theirs: theirs.words ?? [])
        result.words = mergedWords.isEmpty ? nil : Manifest.sortedWords(mergedWords)
        // Keys of a newer version, each on its own.
        func unknown(_ m: Manifest, _ key: String) -> UnknownKey? { m.unknown.first { $0.key == key } }
        let newKeys = theirs.unknown.map(\.key).filter { unknown(ours, $0) == nil }
        result.unknown = (ours.unknown.map(\.key) + newKeys).compactMap { pick(unknown(base, $0), unknown(ours, $0), unknown(theirs, $0)) }

        func nodes(_ m: Manifest) -> [String: StructureNode] {
            Dictionary(m.structure.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let (b, o, t) = (nodes(base), nodes(ours), nodes(theirs))

        func mergeChapter(_ b: Chapter?, _ o: Chapter?, _ t: Chapter?) -> Chapter? {
            guard let any = o ?? t else { return nil }
            return Chapter(
                id: any.id,
                title: pick(b?.title ?? any.title, o?.title ?? any.title, t?.title ?? any.title),
                sceneIDs: mergeList(base: b?.sceneIDs ?? [], ours: o?.sceneIDs ?? [], theirs: t?.sceneIDs ?? []),
                facts: pick(b?.facts ?? any.facts, o?.facts ?? any.facts, t?.facts ?? any.facts)
            )
        }

        let order = mergeList(base: base.structure.map(\.id), ours: ours.structure.map(\.id), theirs: theirs.structure.map(\.id))
        result.structure = order.compactMap { id -> StructureNode? in
            switch (b[id], o[id], t[id]) {
            case (_, .part(let op)?, _), (_, nil, .part(let op)?):
                let bp: Part? = { if case .part(let p)? = b[id] { return p }; return nil }()
                let opart: Part? = { if case .part(let p)? = o[id] { return p }; return nil }()
                let tp: Part? = { if case .part(let p)? = t[id] { return p }; return nil }()
                func chapters(_ p: Part?) -> [String: Chapter] { Dictionary((p?.chapters ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
                let chapterOrder = mergeList(base: bp?.chapters.map(\.id) ?? [], ours: opart?.chapters.map(\.id) ?? [], theirs: tp?.chapters.map(\.id) ?? [])
                let merged = chapterOrder.compactMap { mergeChapter(chapters(bp)[$0], chapters(opart)[$0], chapters(tp)[$0]) }
                return .part(Part(id: id, title: pick(bp?.title ?? op.title, opart?.title ?? op.title, tp?.title ?? op.title), chapters: merged,
                                  facts: pick(bp?.facts ?? op.facts, opart?.facts ?? op.facts, tp?.facts ?? op.facts)))
            default:
                func chapter(_ n: StructureNode?) -> Chapter? { if case .chapter(let c)? = n { return c }; return nil }
                return mergeChapter(chapter(b[id]), chapter(o[id]), chapter(t[id])).map(StructureNode.chapter)
            }
        }

        // A scene moved to different places on both sides ends up once, at its first place.
        var seen = Set<String>()
        for chapter in result.chapters {
            let unique = chapter.sceneIDs.filter { seen.insert($0).inserted }
            if unique != chapter.sceneIDs { result.updateChapter(chapter.id) { $0.sceneIDs = unique } }
        }

        // Book pages like a chapter's scenes; a kind changed on both sides: the main version's.
        func mergePages(_ b: [BookPage], _ o: [BookPage], _ t: [BookPage]) -> [BookPage] {
            func kinds(_ pages: [BookPage]) -> [String: String] {
                Dictionary(pages.map { ($0.sceneID, $0.kind) }, uniquingKeysWith: { a, _ in a })
            }
            let (bk, ok, tk) = (kinds(b), kinds(o), kinds(t))
            return mergeList(base: b.map(\.sceneID), ours: o.map(\.sceneID), theirs: t.map(\.sceneID)).compactMap { id in
                guard let any = ok[id] ?? tk[id] else { return nil }
                return BookPage(kind: pick(bk[id] ?? any, ok[id] ?? any, tk[id] ?? any), sceneID: id)
            }
        }
        result.front = mergePages(base.front, ours.front, theirs.front).filter { seen.insert($0.sceneID).inserted }
        result.back = mergePages(base.back, ours.back, theirs.back).filter { seen.insert($0.sceneID).inserted }
        return result
    }

    /// What two manifests share: the settings they agree on, and their common chapters (by ID)
    /// with their common scenes, in `a`'s order.
    static func commonPart(_ a: Manifest, _ b: Manifest) -> Manifest {
        func agreed<T: Equatable>(_ a: T, _ b: T, else nothing: T) -> T { a == b ? a : nothing }

        var common = a
        common.title = agreed(a.title, b.title, else: "")
        common.authors = agreed(a.authors, b.authors, else: [])
        common.language = agreed(a.language, b.language, else: "")
        common.quotes = agreed(a.quotes, b.quotes, else: nil)
        common.year = agreed(a.year, b.year, else: nil)
        common.license = agreed(a.license, b.license, else: nil)
        common.rights = agreed(a.rights, b.rights, else: nil)
        common.cover = agreed(a.cover, b.cover, else: nil)
        common.epubCSS = agreed(a.epubCSS, b.epubCSS, else: nil)
        common.factFields = agreed(a.factFields, b.factFields, else: nil)
        common.wordGoal = agreed(a.wordGoal, b.wordGoal, else: nil)
        common.unknown = a.unknown.filter(b.unknown.contains)
        common.front = a.front.filter(b.front.contains)
        common.back = a.back.filter(b.back.contains)
        let bWords = Set(b.words ?? [])
        common.words = a.words?.filter { bWords.contains($0) }
        let bNodes = Dictionary(b.structure.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        common.structure = a.structure.filter { bNodes[$0.id] != nil }.map { node in
            func shared(_ c: Chapter) -> Chapter {
                guard let other = b.chapter(withID: c.id) else { return c }
                return Chapter(
                    id: c.id,
                    title: agreed(c.title, other.title, else: ""),
                    sceneIDs: c.sceneIDs.filter(other.sceneIDs.contains),
                    facts: agreed(c.facts, other.facts, else: [])
                )
            }
            switch node {
            case .chapter(let c): return .chapter(shared(c))
            case .part(var p):
                p.chapters = p.chapters.filter { b.chapter(withID: $0.id) != nil }.map(shared)
                if case .part(let other)? = bNodes[p.id] {
                    p.title = agreed(p.title, other.title, else: "")
                    p.facts = agreed(p.facts, other.facts, else: [])
                }
                return .part(p)
            }
        }
        return common
    }

    /// Three-way merge of an ordered list of IDs: keeps both sides' additions (at their place)
    /// and removals; if only one side reordered, its order wins.
    static func mergeList(base: [String], ours: [String], theirs: [String]) -> [String] {
        if ours == base { return theirs }
        if theirs == base { return ours }
        let baseSet = Set(base), theirSet = Set(theirs)
        var result = ours.filter { !(baseSet.contains($0) && !theirSet.contains($0)) }
        for (index, id) in theirs.enumerated() where !baseSet.contains(id) && !result.contains(id) {
            let predecessor = theirs[..<index].reversed().first { result.contains($0) }
            let position = predecessor.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(id, at: position)
        }
        return result
    }
}

extension Manifest {
    /// Adds a scene where `other` has it (after the same predecessor, in the same chapter),
    /// or at the end of the last chapter if that chapter doesn't exist here. A book page
    /// (dedication, foreword …) stays one: where it is here, else as `other` has it.
    public mutating func place(_ id: String, like other: Manifest?) {
        if page(id) != nil { return }
        if let other, let page = other.page(id) {
            insertPage(page, inFront: other.front.contains(page))
            return
        }
        if let chapter = other?.chapter(containing: id), let ours = self.chapter(withID: chapter.id) {
            let order = chapter.sceneIDs
            let predecessor = order[..<(order.firstIndex(of: id) ?? 0)].reversed().first { ours.sceneIDs.contains($0) }
            let position = predecessor.flatMap { ours.sceneIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            moveScene(id, toChapter: chapter.id, at: position)
        } else if let last = chapters.last {
            moveScene(id, toChapter: last.id, at: .max)
        }
    }

    /// Adds a scene that one side of a merge deleted and the writer keeps: where the side that
    /// still has it has it.
    public mutating func putBack(_ id: String, ours: Manifest?, theirs: Manifest?) {
        place(id, like: theirs?.hasText(id) == true ? theirs : ours)
    }
}

extension StructureNode {
    public var id: String {
        switch self {
        case .chapter(let c): c.id
        case .part(let p): p.id
        }
    }
}

// MARK: - Conflicts

/// A file with conflict markers, split into agreed text and places where both sides differ.
public enum ConflictSegment: Equatable {
    case same(String)
    case conflict(main: String, experiment: String)

    /// Parses git's conflict markers; nil if there are none (or they're malformed).
    public static func parse(_ text: String) -> [ConflictSegment]? {
        enum State { case normal, main, base, experiment }
        var segments: [ConflictSegment] = []
        var same = "", main = "", experiment = ""
        var state = State.normal
        var found = false
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            let full = String(line) + (index < lines.count - 1 ? "\n" : "")
            switch state {
            case .normal:
                if line.hasPrefix("<<<<<<<") {
                    if !same.isEmpty { segments.append(.same(same)); same = "" }
                    state = .main
                    found = true
                } else {
                    same += full
                }
            case .main:
                if line.hasPrefix("|||||||") { state = .base }
                else if line == "=======" { state = .experiment }
                else { main += full }
            case .base:
                if line == "=======" { state = .experiment }
            case .experiment:
                if line.hasPrefix(">>>>>>>") {
                    segments.append(.conflict(main: main, experiment: experiment))
                    main = ""; experiment = ""
                    state = .normal
                } else {
                    experiment += full
                }
            }
        }
        guard found, state == .normal else { return nil }
        if !same.isEmpty { segments.append(.same(same)) }
        return segments
    }
}

public struct MergeConflict: Identifiable, Equatable {
    public enum Kind: Equatable {
        /// Both sides changed the same paragraphs.
        case text([ConflictSegment])
        /// Deleted in the main version, edited in the experiment.
        case deletedInMain
        /// Edited in the main version, deleted in the experiment.
        case deletedInExperiment
        /// Can't be merged line by line (e.g. an image): pick one side.
        case whole
    }

    public let path: String
    public let kind: Kind
    public var id: String { path }

    public init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }

    public var sceneID: String? {
        guard path.hasPrefix(SceneFile.folder + "/"), path.hasSuffix(".md") else { return nil }
        return String(path.dropFirst(SceneFile.folder.count + 1).dropLast(3))
    }
}

public enum ConflictResolution: Equatable, Codable {
    case text(String)
    case keep
    case delete
    case main
    case experiment
}

/// What the writer has decided about a merge's conflicts so far.
public struct MergeDecisions: Equatable, Codable {
    public enum Choice: Equatable, Codable {
        case main, experiment, both
        case custom(String)
    }

    /// Per file: the choice for each conflicting passage (by segment index).
    public var passages: [String: [Int: Choice]] = [:]
    /// Per file, for whole-file decisions (deleted on one side, or not mergeable as text).
    public var wholeFile: [String: ConflictResolution] = [:]

    public init() {}

    public func isResolved(_ conflict: MergeConflict) -> Bool {
        switch conflict.kind {
        case .text(let segments):
            let needed = segments.indices.filter { if case .conflict = segments[$0] { return true } else { return false } }
            return needed.allSatisfy { passages[conflict.path]?[$0] != nil }
        default:
            return wholeFile[conflict.path] != nil
        }
    }

    /// What becomes of the file; nil while something in it is undecided.
    public func resolution(for conflict: MergeConflict) -> ConflictResolution? {
        switch conflict.kind {
        case .text(let segments):
            guard isResolved(conflict) else { return nil }
            let text = segments.enumerated().map { index, segment -> String in
                switch segment {
                case .same(let text):
                    return text
                case .conflict(let main, let experiment):
                    switch passages[conflict.path]?[index] {
                    case .main?: return main
                    case .experiment?: return experiment
                    case .both?: return main + (main.hasSuffix("\n") ? "\n" : "\n\n") + experiment
                    case .custom(let text)?: return text.hasSuffix("\n") ? text : text + "\n"
                    case nil: return main
                    }
                }
            }.joined()
            return .text(text)
        default:
            return wholeFile[conflict.path]
        }
    }
}

// MARK: - Scenes

extension SceneFile {
    /// Merges a scene both sides changed: the front matter key by key, and the prose where only
    /// one side changed it. The title block sits right above the first paragraph, so a title
    /// change on one side and an edit of the opening on the other would otherwise collide.
    /// `bothChangedProse`: the prose still has to be merged as text (`scene` has `ours`).
    public static func mergingParts(base: SceneFile?, ours: SceneFile, theirs: SceneFile) -> (scene: SceneFile, bothChangedProse: Bool) {
        var merged = SceneFile.mergingFrontMatter(base: base, ours: ours, theirs: theirs)
        if ours.body == theirs.body || base?.body == theirs.body {
            merged.body = ours.body
        } else if base?.body == ours.body {
            merged.body = theirs.body
        } else {
            return (merged, true)
        }
        return (merged, false)
    }
}
