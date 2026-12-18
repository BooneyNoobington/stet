import Foundation
import ZadurKit

// "Sichern unter …" and backups, with the Mac's rules (shared: `BookCopy`, `Backup`).

/// Where backups go: a folder of the app's ("Auf meinem iPad › Zadur › Backups"), or one the
/// writer chose in Files, such as in iCloud Drive or Nextcloud, with iOS's permission for it.
struct BackupFolder: Equatable {
    /// iOS's permission for the chosen folder; nil: the app's own.
    var bookmark: Data?

    static var own: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups", isDirectory: true)
    }

    init(bookmark: Data? = nil) { self.bookmark = bookmark }

    /// From the folder chooser.
    init(chosen url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        bookmark = try url.bookmarkData()
    }

    /// The folder, usable as long as this exists.
    final class Access {
        let url: URL
        private let isScoped: Bool

        fileprivate init(_ folder: BackupFolder) throws {
            if let bookmark = folder.bookmark {
                var stale = false
                url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
                isScoped = url.startAccessingSecurityScopedResource()
            } else {
                url = BackupFolder.own
                isScoped = false
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }

        deinit { if isScoped { url.stopAccessingSecurityScopedResource() } }
    }

    func open() throws -> Access { try Access(self) }
}

struct BackupSettings: Equatable {
    var automatic = false
    var keep = 10
    var folder = BackupFolder()

    static var stored: BackupSettings {
        let defaults = UserDefaults.standard
        return BackupSettings(automatic: defaults.bool(forKey: "backupAutomatic"), keep: defaults.object(forKey: "backupKeep") as? Int ?? 10,
                              folder: BackupFolder(bookmark: defaults.data(forKey: "backupFolder")))
    }

    func store() {
        let defaults = UserDefaults.standard
        defaults.set(automatic, forKey: "backupAutomatic")
        defaults.set(keep, forKey: "backupKeep")
        defaults.set(folder.bookmark, forKey: "backupFolder")
    }
}

enum BookBackup {
    /// A checked backup of a book into `folder`, then the oldest ones beyond `keep` go.
    static func make(of book: URL, title: String, in folder: URL, keep: Int, date: Date = Date()) throws -> URL {
        let target = try Backup.freeFile(in: folder, title: title, book: book, date: date)  // first: is the folder there?
        let zip = try Backup.pack(book)
        defer { try? FileManager.default.removeItem(at: zip.deletingLastPathComponent()) }
        // Coordinated: iCloud Drive or Nextcloud may be working in that folder.
        var problem: NSError?
        var moved: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &problem) { target in
            moved = Result { try FileManager.default.moveItem(at: zip, to: target) }
        }
        if let problem { throw problem }
        try moved.get()
        try Backup.rotate(in: folder, title: title, book: book, keep: keep)
        return target
    }

    /// Unpacks a backup chosen in Files into `folder`, as a book the shelf shows.
    static func restore(_ zip: URL, into folder: URL) throws -> URL {
        let access = zip.startAccessingSecurityScopedResource()
        defer { if access { zip.stopAccessingSecurityScopedResource() } }
        // Coordinated: a file that's only in the cloud so far is downloaded first.
        var problem: NSError?
        var unpacked: Result<URL, Error> = .failure(Backup.BackupError.damaged(zip))
        NSFileCoordinator().coordinate(readingItemAt: zip, options: .withoutChanges, error: &problem) { zip in
            unpacked = Result { try Backup.unpack(zip, into: folder) }
        }
        if let problem { throw problem }
        var book = try unpacked.get()
        if book.pathExtension != "crea" {  // from when Zadur was called Stet
            let location = AppModel.freeLocation(for: book.deletingPathExtension().lastPathComponent + ".crea", in: folder)
            try FileManager.default.moveItem(at: book, to: location)
            book = location
        }
        do {
            _ = try MobileBook(url: book)
        } catch {
            try? FileManager.default.removeItem(at: book)
            throw error
        }
        return book
    }
}

extension AppModel {
    // MARK: Sichern unter

    /// The copy's suggested name: the folder's, as the title stays the same.
    var suggestedCopyName: String { book.map { $0.url.deletingPathExtension().lastPathComponent + " Kopie" } ?? "" }

    /// Copies the open book and continues in the copy. The original keeps everything up to this
    /// moment, typed text included.
    func saveCopy(named name: String, keepServer: Bool) async {
        guard let book, !busy else { return }
        await takeSnapshot()  // writes what's typed to disk first
        let source = book.url, selected = selectedSceneID
        await perform("Sichern unter") {
            let destination = Self.freeLocation(for: Self.folderName(for: name) + ".crea", in: Self.booksFolder)
            let copy = try await quiet.alone(cancelling: true) {
                try await timed("Kopie") {
                    try MobileBook.copy(source, to: destination, keepServer: keepServer)
                    return try MobileBook(url: destination)
                }
            }
            await closeBook()
            try await show(copy)
            selectedSceneID = selected
            refreshLocalBooks()
            status = "Du schreibst jetzt in der Kopie „\(destination.deletingPathExtension().lastPathComponent)“ weiter."
        }
    }

    // MARK: Backups

    /// This book's backups in the backup folder, newest first.
    func listBackups() {
        guard let book, let access = try? backupSettings.folder.open() else {
            backups = []
            return
        }
        backups = withExtendedLifetime(access) { Backup.list(in: access.url, title: book.title, book: book.url) }
    }

    /// "Jetzt sichern".
    func backUp() async {
        guard let book, !isBackingUp else { return }
        isBackingUp = true
        defer { isBackingUp = false }
        await persistEditor()
        let time = BackgroundTime("Backup")
        defer { time.end() }
        let settings = backupSettings, url = book.url, title = book.title
        do {
            // On the git queue and beside no sync: nothing changes the history meanwhile.
            // Writing goes on.
            _ = try await quiet.alone(cancelling: false) {
                try await timed("Backup") {
                    let access = try settings.folder.open()
                    return try withExtendedLifetime(access) { try BookBackup.make(of: url, title: title, in: access.url, keep: settings.keep) }
                }
            }
            backupProblem = nil
        } catch {
            backupProblem = error.localizedDescription
            record("Backup fehlgeschlagen: \(error.localizedDescription)")
        }
        if self.book === book { listBackups() }
    }

    /// At most once a day, on opening a book and after saving a version. Quiet: a problem shows
    /// in the backup sheet, and once as a message.
    func backUpIfDue() async {
        guard backupSettings.automatic, book != nil, openMerge == nil else { return }
        listBackups()
        if let last = backups.first?.date, Date().timeIntervalSince(last) < Backup.automaticInterval { return }
        let knownProblem = backupProblem
        await backUp()
        if let backupProblem {
            if backupProblem != knownProblem { say("Kein Backup: \(backupProblem)", problem: true) }
        } else if !busy, status.isEmpty {
            say("Backup angelegt")
        }
    }

    func restoreBackup(_ zip: URL) async {
        await perform("Backup wiederherstellen") {
            let folder = Self.booksFolder
            let book = try await timed("Wiederherstellen") { try MobileBook(url: try BookBackup.restore(zip, into: folder)) }
            refreshLocalBooks()
            try await show(book)
        }
    }
}
