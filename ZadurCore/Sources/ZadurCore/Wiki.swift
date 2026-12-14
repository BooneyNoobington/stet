import Foundation

// MARK: - Book

extension Book {
    public var wikiFolder: WikiFolder { WikiFolder(book: url) }

    /// All entries, by kind and title.
    public func wikiEntries() -> [WikiEntry] { wikiFolder.entries() }

    public func saveWiki(_ entry: WikiEntry) throws { try wikiFolder.save(entry) }

    /// A new entry with a file name from its title (kept when the title changes later).
    @discardableResult
    public func createWiki(title: String, kind: WikiKind) throws -> WikiEntry {
        try wikiFolder.create(title: title, kind: kind)
    }

    public func deleteWiki(_ entry: WikiEntry) throws { try wikiFolder.delete(entry) }

    /// The entry a name (title or alias) belongs to.
    public func wikiEntry(named name: String) -> WikiEntry? { wikiFolder.entry(named: name) }

    /// Scenes (in reading order) where an entry's names occur, with how often.
    public func appearances(of entry: WikiEntry) -> [(sceneID: String, count: Int)] {
        wikiFolder.appearances(of: entry, in: manifest.sceneIDs) { try? readScene($0).body }
    }
}

// MARK: - Taking the wiki along (e.g. into a sequel)

public struct WikiImport: Equatable {
    /// Titles of the entries that were added.
    public var added: [String] = []
    /// Titles of entries this book already had (by one of their names); left as they are.
    public var skipped: [String] = []
}

public enum WikiTransferError: Error, LocalizedError, Equatable {
    case empty
    case nothingFound(String)
    case zipFailed(String)

    public var errorDescription: String? {
        switch self {
        case .empty: "Das Wiki dieses Buchs ist noch leer."
        case .nothingFound(let name): "In „\(name)“ gibt es keine Wiki-Einträge."
        case .zipFailed(let detail): "Das Archiv ließ sich nicht verarbeiten: \(detail)"
        }
    }
}

extension Book {
    /// The whole wiki as a ZIP file: a folder "Wiki" with one Markdown file per entry, readable
    /// in any text editor and importable into another book.
    public func exportWiki(to destination: URL) throws {
        let entries = wikiEntries()
        guard !entries.isEmpty else { throw WikiTransferError.empty }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("zadur-wiki-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        let folder = temp.appendingPathComponent("Wiki")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for entry in entries {
            try Data(entry.serialized().utf8).write(to: folder.appendingPathComponent("\(entry.id).md"))
        }
        let archive = temp.appendingPathComponent("wiki.zip")
        let result = try Tools.run(URL(fileURLWithPath: "/usr/bin/zip"), ["-q", "-r", "-X", archive.path, "Wiki"], in: temp)
        guard result.status == 0 else { throw WikiTransferError.zipFailed(result.errors) }
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: archive, to: destination)
    }

    /// Entries from another book (`.crea`), an exported ZIP, or a folder of Markdown files.
    public static func wikiEntries(at source: URL) throws -> [WikiEntry] {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isFolder) else { throw WikiTransferError.nothingFound(source.lastPathComponent) }
        if !isFolder.boolValue {
            try ZipCheck.check(source)  // a link in there could pull any file into the wiki
            let temp = fm.temporaryDirectory.appendingPathComponent("zadur-wiki-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: temp) }
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            let result = try Tools.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-q", source.path, "-d", temp.path])
            guard result.status == 0 else { throw WikiTransferError.zipFailed(result.errors) }
            return try wikiEntries(inFolder: temp, name: source.lastPathComponent)
        }
        return try wikiEntries(inFolder: source, name: source.lastPathComponent)
    }

    private static func wikiEntries(inFolder folder: URL, name: String) throws -> [WikiEntry] {
        let fm = FileManager.default
        var candidates = [folder.appendingPathComponent(WikiEntry.folder), folder.appendingPathComponent("Wiki"), folder]
        // An archive may hold one folder around everything.
        let inside = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") && !$0.hasPrefix("__MACOSX") }
        if inside.count == 1 { candidates.append(folder.appendingPathComponent(inside[0])) }
        for candidate in candidates {
            let files = ((try? fm.contentsOfDirectory(atPath: candidate.path)) ?? []).filter { $0.lowercased().hasSuffix(".md") && !$0.hasPrefix(".") }
            guard !files.isEmpty else { continue }
            return files.sorted().compactMap { file in
                guard let data = fm.contents(atPath: candidate.appendingPathComponent(file).path) else { return nil }
                return WikiEntry.parse(id: String(file.dropLast(3)), text: String(decoding: data, as: UTF8.self))
            }
        }
        throw WikiTransferError.nothingFound(name)
    }

    /// Adds the entries this book doesn't have yet (matched by any of their names, ignoring
    /// case), with their aliases, facts and notes. Existing entries stay as they are.
    @discardableResult
    public func importWiki(_ entries: [WikiEntry]) throws -> WikiImport {
        var report = WikiImport()
        let current = wikiEntries()
        var names = Set(current.flatMap(\.names).map { $0.lowercased() })
        var ids = Set(current.map { $0.id.lowercased() })
        for entry in entries {
            if entry.names.contains(where: { names.contains($0.lowercased()) }) {
                report.skipped.append(entry.title)
                continue
            }
            // Names compared and kept in NFC (Crea spec §2.3): a source may hand out decomposed ones.
            // (On disk the Mac decomposes them again; git's index keeps NFC.)
            let base = (entry.id.isEmpty ? Self.slug(entry.title) : entry.id).precomposedStringWithCanonicalMapping
            var id = base
            var counter = 2
            while ids.contains(id.lowercased()) {
                id = "\(base)-\(counter)"
                counter += 1
            }
            var copy = WikiEntry(id: id, title: entry.title, kind: entry.kind, aliases: entry.aliases, facts: entry.facts,
                                 body: entry.body, notMeant: entry.notMeant)
            copy.unknown = entry.unknown
            try saveWiki(copy)
            ids.insert(id.lowercased())
            names.formUnion(entry.names.map { $0.lowercased() })
            report.added.append(entry.title)
        }
        return report
    }
}
