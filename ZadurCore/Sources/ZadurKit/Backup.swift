import Foundation

/// Backups: the whole book – history, experiments, milestones, feedback – as one ZIP file.
///
/// One file is what file-sync services handle well, so unlike a live book, a backup may sit in
/// Nextcloud, Dropbox or iCloud. The ZIP is written to a temporary place, checked, and only then
/// moved into the target folder, so a half-written backup never appears there.
/// Per-device state (`.local/`) is left out.
///
/// Names, lists, rotation and restoring are the same on the Mac and the iPad. The ZIP itself the
/// Mac makes with macOS's `zip` (ZadurCore), the iPad with `ZipArchive`.
public enum Backup {
    public struct Info: Equatable, Identifiable, Sendable {
        public let url: URL
        public let date: Date
        public let size: Int
        public var id: String { url.path }
    }

    public enum BackupError: Error, LocalizedError {
        case toolFailed(String, String)
        case damaged(URL)
        case noBookInside(URL)
        case folderUnavailable(URL)

        public var errorDescription: String? {
            switch self {
            case .toolFailed(let tool, let detail): "\(tool) ist gescheitert: \(detail)"
            case .damaged(let url): "Das Backup „\(url.lastPathComponent)“ ist beschädigt."
            case .noBookInside(let url): "In „\(url.lastPathComponent)“ steckt kein Zadur-Buch."
            case .folderUnavailable(let url): "Der Backup-Ordner „\(url.path)“ ist nicht erreichbar (z. B. Platte nicht angeschlossen)."
            }
        }
    }

    /// An automatic backup is made at most this often.
    public static let automaticInterval: TimeInterval = 20 * 60 * 60
    public static let explanation = "Ein Backup ist eine einzige ZIP-Datei mit dem ganzen Buch: Historie, Experimente, Meilensteine, Feedback. Eine einzelne Datei verträgt sich mit Nextcloud, iCloud & Co."

    package static let suffix = ".crea.zip"
    /// Backups from when Zadur was called Stet.
    static let legacySuffix = ".stet.zip"
    /// Folders that are books, the former name's too.
    package static let bookExtensions: Set<String> = ["crea", "stet"]
    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f
    }()

    /// "Der Leuchtturm im Nebel – Backup 2026-11-20 1430.crea.zip". A book whose folder is called
    /// something else, such as a copy ("Sichern unter …" keeps the title), has that in it too:
    /// "Der Leuchtturm im Nebel (Leuchtturm Kopie) – Backup …".
    public static func fileName(title: String, book: URL, date: Date = Date()) -> String {
        "\(prefix(title: title, book: book))\(stampFormatter.string(from: date))\(suffix)"
    }

    static func prefix(title: String, book: URL) -> String {
        let folder = book.deletingPathExtension().lastPathComponent
        return plainPrefix(title: title, book: book, folder: isNamed(folder, like: title) ? nil : folder)
    }

    private static func plainPrefix(title: String, book: URL, folder: String? = nil) -> String {
        let title = title.isEmpty ? book.deletingPathExtension().lastPathComponent : title
        let safe = (title + (folder.map { " (\($0))" } ?? "")).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe) – Backup "
    }

    /// "der-leuchtturm-im-nebel" is named like "Der Leuchtturm im Nebel".
    private static func isNamed(_ folder: String, like title: String) -> Bool {
        let letters = { (text: String) in text.lowercased().filter { $0.isLetter || $0.isNumber } }
        return title.isEmpty || letters(folder) == letters(title)
    }

    /// Where a new backup goes in `folder`: the standard name, numbered if there is one already.
    public static func freeFile(in folder: URL, title: String, book: URL, date: Date = Date()) throws -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw BackupError.folderUnavailable(folder)
        }
        let name = fileName(title: title, book: book, date: date)
        var target = folder.appendingPathComponent(name)
        var counter = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent(name.replacingOccurrences(of: suffix, with: " (\(counter))\(suffix)"))
            counter += 1
        }
        return target
    }

    /// This book's backups in `folder`, newest first. Not those of another book with the same
    /// title: what's listed here is also what `rotate` removes.
    public static func list(in folder: URL, title: String, book: URL) -> [Info] {
        let fm = FileManager.default
        let prefix = prefix(title: title, book: book), plain = plainPrefix(title: title, book: book)
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
        return files
            .filter { file in
                let name = file.lastPathComponent
                guard name.hasSuffix(suffix) || name.hasSuffix(legacySuffix) else { return false }
                // Only the title in its name: whose it is, the folder inside says. (If that can't
                // be read, it's the book's that would be called this.)
                if name.hasPrefix(plain) { return folderInside(file).map { $0 == book.deletingPathExtension().lastPathComponent } ?? (plain == prefix) }
                return name.hasPrefix(prefix)
            }
            .map { url in
                let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
                let stamp = url.lastPathComponent.dropFirst((url.lastPathComponent.hasPrefix(plain) ? plain : prefix).count).prefix(15)
                let date = stampFormatter.date(from: String(stamp)) ?? values?.creationDate ?? .distantPast
                return Info(url: url, date: date, size: values?.fileSize ?? 0)
            }
            .sorted { $0.date > $1.date || ($0.date == $1.date && $0.url.lastPathComponent > $1.url.lastPathComponent) }
    }

    /// The name of the book folder in a backup, without its extension: the ZIP's first entry.
    /// Nil if it can't be read, or only by downloading the file from iCloud or Nextcloud first.
    static func folderInside(_ zip: URL) -> String? {
        var info = stat()
        guard lstat(zip.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0,
              let file = try? FileHandle(forReadingFrom: zip) else { return nil }
        defer { try? file.close() }
        let header = [UInt8]((try? file.read(upToCount: 30)) ?? Data())
        guard header.count == 30, header.u32(0) == 0x0403_4b50,
              let name = try? file.read(upToCount: Int(header.u16(26))),
              let folder = String(decoding: name, as: UTF8.self).split(separator: "/").first else { return nil }
        return (String(folder) as NSString).deletingPathExtension
    }

    /// Keeps the newest `keep` backups of this book in `folder`; returns what was removed.
    @discardableResult
    public static func rotate(in folder: URL, title: String, book: URL, keep: Int) throws -> [URL] {
        let old = list(in: folder, title: title, book: book).dropFirst(max(1, keep)).map(\.url)
        for url in old { try FileManager.default.removeItem(at: url) }
        return old
    }

    /// A folder for work in progress; removed by the caller.
    package static func workFolder(_ purpose: String) throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("zadur-\(purpose)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return work
    }

    /// Moves the book out of an unpacked backup into `folder`. An existing book of the same name
    /// stays; the restored one gets "(wiederhergestellt)" then.
    package static func place(unpacked work: URL, of zip: URL, into folder: URL) throws -> URL {
        let fm = FileManager.default
        guard let inside = (try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil))?
            .first(where: { bookExtensions.contains($0.pathExtension) && fm.fileExists(atPath: $0.appendingPathComponent(Manifest.fileName).path) })
        else { throw BackupError.noBookInside(zip) }

        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(inside.lastPathComponent)
        var counter = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(inside.deletingPathExtension().lastPathComponent) (wiederhergestellt\(counter > 2 ? " \(counter - 1)" : "")).\(inside.pathExtension)")
            counter += 1
        }
        try fm.moveItem(at: inside, to: target)
        return target
    }

    // MARK: With ZipArchive

    /// Writes a checked backup of the book folder to a temporary place. Move it where it belongs
    /// (and remove its folder).
    public static func pack(_ book: URL) throws -> URL {
        let work = try workFolder("backup")
        do {
            let zip = work.appendingPathComponent("backup.zip")
            try ZipArchive.write(book, to: zip) { path in
                path == SceneFile.deviceFolder || (path as NSString).lastPathComponent == ".DS_Store"
            }
            try ZipArchive.verify(zip)
            return zip
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    /// Unpacks a backup into `folder` and returns where the book is. A backup may come from
    /// someone else: nothing in it may point or land outside the book.
    public static func unpack(_ zip: URL, into folder: URL) throws -> URL {
        let work = try workFolder("restore")
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try ZipArchive.extract(zip, into: work)
        } catch is ZipArchive.Problem {
            throw BackupError.damaged(zip)
        }
        return try place(unpacked: work, of: zip, into: folder)
    }
}
