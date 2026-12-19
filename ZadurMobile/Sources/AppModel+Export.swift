import Foundation
import ZadurKit

/// A book as a file, ready to go where the writer wants it.
struct ExportedFile: Equatable {
    /// In a folder of its own that the next export clears away.
    let file: URL
    let format: ExportFormat
    let stamp: ExportStamp
}

extension MobileBook {
    var content: BookContent { BookContent(manifest: manifest, folder: url, readScene: readScene) }

    /// What an export says about itself: the version the book is at now.
    func exportStamp(author: Author?, date: Date = Date()) async -> ExportStamp {
        let versions = versions(author: author)
        return ExportStamp(commit: repository.headCommit ?? "", date: date,
                           versionName: await versions.displayName(ofBranch: await versions.currentBranch()), words: totalWords())
    }
}

/// Exporting, with the Mac's rules: pending changes become a version first, so the stamp in the
/// file names exactly the text it holds, and a mark in the Verlauf says what was exported when.
/// The files themselves are ZadurKit's (`BookExport`), as there's no Pandoc and no Typst here.
extension AppModel {
    /// The book's quotation marks (chosen in „Buch-Details“).
    var defaultExportQuotes: ExportQuotes { ExportQuotes(book?.manifest.quoteStyle ?? .guillemets) }

    nonisolated static var exportsFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true) }

    /// As the Mac suggests it: "Sommer (Manuskript).pdf".
    nonisolated static func exportName(for title: String, _ format: ExportFormat) -> String {
        folderName(for: title) + (format == .pdfManuscript ? " (Manuskript)" : "") + "." + format.fileExtension
    }

    /// Nil if it didn't work; the reason is in `status`.
    func export(_ options: ExportOptions) async -> ExportedFile? {
        guard let book else { return nil }
        await persistEditor()
        var exported: ExportedFile?
        await perform("Exportieren", keepsText: true) {
            let author = author, minutes = activeMinutes.count
            let saved = try await background { try book.saveVersion(author: author, activeMinutes: minutes) }
            if saved != nil { activeMinutes.removeAll() }
            let stamp = await book.exportStamp(author: author)

            let folder = Self.exportsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let file = folder.appendingPathComponent(Self.exportName(for: book.title, options.format))
            try await timed("Export (\(options.format.label))") {
                try? FileManager.default.removeItem(at: Self.exportsFolder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try BookExport.write(book.content, options: options, stamp: stamp, to: file)
            }
            try await book.versions(author: author).markExport(options.format, fileName: file.lastPathComponent, fallbackName: book.fallbackAuthor.name)
            try await show(book)
            exported = ExportedFile(file: file, format: options.format, stamp: stamp)
            if saved != nil { versionSaved() } else { sendByItself() }
        }
        if let exported { stampExport(exported.file) }
        return exported
    }

    /// The file gets a timestamp of its own, if the writer has them: later it shows that this very
    /// file was there on that day.
    private func stampExport(_ file: URL) {
        guard proofs.timestampsOn, let book else { return }
        let stampBook = book.stamps(author: author)
        Task {
            let time = BackgroundTime("Zeitstempel")
            defer { time.end() }
            do { try await stampBook.queueFile(file) } catch { return }
            while isStamping { try? await Task.sleep(for: .milliseconds(100)) }  // the version's own, say
            await fetchStamps()
        }
    }

    func stamps(forFile file: URL) async -> [StampRecord] {
        guard let book else { return [] }
        return (try? await book.stamps().forFile(file)) ?? []
    }
}
