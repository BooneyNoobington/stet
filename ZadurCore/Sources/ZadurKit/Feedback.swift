import Foundation
import ImageIO
import Yams

// What readers sent back: the book's `feedback/` folder (Crea spec §8), the same on the Mac and
// on the device.

/// A comment someone made in a Word document (imported from a returned .docx).
public struct WordComment: Equatable {
    public var author: String
    public var text: String
    /// The passage the comment was attached to.
    public var anchor: String
    /// Already placed as a comment in the manuscript.
    public var placed: Bool

    public init(author: String, text: String, anchor: String, placed: Bool = false) {
        self.author = author
        self.text = text
        self.anchor = anchor
        self.placed = placed
    }
}

/// One piece of feedback in the book's `feedback/` folder: who, when, on which version, the text,
/// attachments (e.g. a photo of a marked-up printout) and comments imported from Word.
public struct FeedbackEntry: Identifiable, Equatable {
    public static let folder = "feedback"
    public static let attachmentsFolder = "feedback/attachments"

    public let id: String
    public var from: String
    public var received: Date
    /// The export mark or milestone (tag) this feedback is about.
    public var refersTo: String?
    public var isDone = false
    public var text: String
    public var attachments: [String] = []
    public var wordComments: [WordComment] = []
    /// Front-matter keys Zadur doesn't know (another program's): kept as they are.
    public var unknown: [Manifest.UnknownKey] = []
    static let knownKeys: Set<String> = ["from", "received", "refersTo", "status", "attachments", "wordComments"]

    public var path: String { "\(Self.folder)/\(id).md" }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    func serialized() -> String {
        func str(_ s: String) -> Node { Node(s, Tag(.str), .doubleQuoted) }
        var pairs: [(Node, Node)] = [
            ("from", str(from)),
            ("received", Node(Self.dayFormatter.string(from: received))),
        ]
        if let refersTo { pairs.append(("refersTo", str(refersTo))) }
        pairs.append(("status", Node(isDone ? "done" : "open")))
        if !attachments.isEmpty { pairs.append(("attachments", Node(attachments.map(str)))) }
        if !wordComments.isEmpty {
            pairs.append(("wordComments", Node(wordComments.map { c in
                Manifest.mapping([("author", str(c.author)), ("anchor", str(c.anchor)), ("text", str(c.text)), ("placed", Node(c.placed ? "true" : "false"))])
            })))
        }
        for extra in unknown { pairs.append((Node(extra.key), extra.value)) }
        return "---\n" + Manifest.emit(Node(pairs)) + "---\n" + text
    }

    /// The comments still to be put into the text.
    public var openComments: [WordComment] { wordComments.filter { !$0.placed } }

    static func parse(id: String, text: String) -> FeedbackEntry? {
        guard let (_, yaml, body) = SceneFile.splitFrontMatter(text),
              let map = (try? Yams.compose(yaml: yaml))?.mapping
        else { return nil }
        var entry = FeedbackEntry(
            id: id,
            from: map["from"]?.string ?? "",
            received: map["received"]?.string.flatMap(dayFormatter.date(from:)) ?? .distantPast,
            refersTo: map["refersTo"]?.string,
            text: body
        )
        entry.isDone = map["status"]?.string == "done"
        entry.attachments = map["attachments"]?.sequence?.compactMap(\.string) ?? []
        entry.wordComments = map["wordComments"]?.sequence?.compactMap { node in
            guard let m = node.mapping else { return nil }
            return WordComment(author: m["author"]?.string ?? "", text: m["text"]?.string ?? "",
                               anchor: m["anchor"]?.string ?? "", placed: m["placed"]?.string == "true")
        } ?? []
        entry.unknown = map.compactMap { pair in
            guard let key = pair.key.string, !knownKeys.contains(key) else { return nil }
            return Manifest.UnknownKey(key: key, value: pair.value)
        }
        return entry
    }
}

/// The book's `feedback/` folder.
public struct FeedbackFolder {
    /// The book's folder.
    public let book: URL

    public init(book: URL) {
        self.book = book
    }

    private var url: URL { book.appendingPathComponent(FeedbackEntry.folder) }
    private var attachments: URL { book.appendingPathComponent(FeedbackEntry.attachmentsFolder) }

    /// Open entries first, newest first.
    public func entries() -> [FeedbackEntry] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return files.filter { $0.hasSuffix(".md") }.compactMap { entry(String($0.dropLast(3))) }
            .sorted { ($0.isDone ? 1 : 0, -$0.received.timeIntervalSince1970, $0.id) < ($1.isDone ? 1 : 0, -$1.received.timeIntervalSince1970, $1.id) }
    }

    /// The entry as it is on disk now.
    public func entry(_ id: String) -> FeedbackEntry? {
        guard let data = FileManager.default.contents(atPath: url.appendingPathComponent("\(id).md").path) else { return nil }
        return FeedbackEntry.parse(id: id, text: String(decoding: data, as: UTF8.self))
    }

    public func save(_ entry: FeedbackEntry) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(entry.serialized().utf8).write(to: book.appendingPathComponent(entry.path), options: .atomic)
    }

    /// Creates an entry; attachments are copied into `feedback/attachments/`, photos without the
    /// place where they were taken.
    @discardableResult
    public func add(from: String, received: Date = Date(), refersTo: String?, text: String,
                    attachments files: [URL] = [], wordComments: [WordComment] = []) throws -> FeedbackEntry {
        let received = Calendar.current.startOfDay(for: received)  // entries store the day only
        let day = FeedbackEntry.dayFormatter.string(from: received)
        let id = "\(day)-\(Slug.make(from.isEmpty ? "Rueckmeldung" : from))-\(ZadurID.make())"
        var entry = FeedbackEntry(id: id, from: from, received: received, refersTo: refersTo, text: text)
        entry.wordComments = wordComments
        let fm = FileManager.default
        do {
            for file in files {
                try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
                let target = freePlace(for: "\(id)-\(file.lastPathComponent)")
                if let data = try Self.withoutLocation(file) {
                    try data.write(to: target, options: .atomic)
                } else {
                    try fm.copyItem(at: file, to: target)
                }
                entry.attachments.append("\(FeedbackEntry.attachmentsFolder)/\(target.lastPathComponent)")
            }
            try save(entry)
        } catch {
            for path in entry.attachments { if let file = attachment(path) { try? fm.removeItem(at: file) } }
            throw error
        }
        return entry
    }

    /// Two photos may have the same name: "….jpg", then "…-2.jpg".
    private func freePlace(for name: String) -> URL {
        var place = attachments.appendingPathComponent(name)
        let ext = place.pathExtension, base = place.deletingPathExtension().lastPathComponent
        var counter = 2
        while FileManager.default.fileExists(atPath: place.path) {
            place = attachments.appendingPathComponent("\(base)-\(counter)" + (ext.isEmpty ? "" : ".\(ext)"))
            counter += 1
        }
        return place
    }

    /// A photo of a printout may say where it was taken, and the book goes to a server and to
    /// others. The picture itself stays as it is; nil if there's no place in it.
    private static func withoutLocation(_ file: URL) throws -> Data? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyGPSDictionary] != nil
        else { return nil }
        return try CoverFile.withoutLocation(file)
    }

    /// An attachment's file: `feedback/attachments/<name>` as Zadur writes it, or only its name.
    /// Nil for anything else: an entry may come from others, and deleting it deletes its
    /// attachments, so no path may lead out of the folder.
    public func attachment(_ path: String) -> URL? {
        let prefix = FeedbackEntry.attachmentsFolder + "/"
        let name = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else { return nil }
        return attachments.appendingPathComponent(name)
    }

    /// An attachment's name without the "<entry's ID>-" it's stored under.
    public static func displayName(ofAttachment path: String, in entry: FeedbackEntry) -> String {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix(entry.id + "-") ? String(name.dropFirst(entry.id.count + 1)) : name
    }

    /// Removes an entry and its attachments (they stay in the history).
    public func delete(_ entry: FeedbackEntry) throws {
        let fm = FileManager.default
        try fm.removeItem(at: book.appendingPathComponent(entry.path))
        for path in entry.attachments { if let file = attachment(path) { try? fm.removeItem(at: file) } }
    }

    /// Notes that these of the entry's comments (by their place in its list) are in the text now.
    public func markPlaced(_ comments: [Int], of entry: FeedbackEntry) throws {
        guard var current = self.entry(entry.id) else { return }
        for index in comments {
            // The file may have changed since (a sync): the same comment, wherever it is now.
            let comment = entry.wordComments[index]
            let same = current.wordComments.indices.filter { current.wordComments[$0] == comment }
            guard let found = same.contains(index) ? index : same.first else { continue }
            current.wordComments[found].placed = true
        }
        try save(current)
    }

    /// The text around each of the entry's comments, read again from the Word file it came with;
    /// nil where that's gone.
    public func surroundings(of entry: FeedbackEntry) -> [Surroundings?] {
        var found = entry.attachments.filter { $0.lowercased().hasSuffix(".docx") }
            .flatMap { path in attachment(path).flatMap { try? WordDocument.comments(in: $0) } ?? [] }
        // Both lists are in the order of the Word text, so of two equal comments ("Wiederholung"
        // on the same word twice) the first is the first.
        return entry.wordComments.map { comment in
            guard let index = found.firstIndex(where: { $0.comment.author == comment.author && $0.comment.text == comment.text && $0.comment.anchor == comment.anchor })
            else { return nil }
            let item = found.remove(at: index)
            return Surroundings(before: item.before, after: item.after)
        }
    }
}

/// The text before and after a passage.
public struct Surroundings: Equatable {
    public var before: String
    public var after: String

    public init(before: String = "", after: String = "") {
        self.before = before
        self.after = after
    }
}
