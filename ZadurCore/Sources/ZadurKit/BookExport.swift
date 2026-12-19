import Foundation

/// The files an export starts from (ZadurKit's Templates; iOS signs no bundle with a folder called
/// Resources in it): the Word template and the e-book's stylesheet, the same for Zadur's own export
/// and for the Mac's with Pandoc.
public enum ExportTemplate {
    public static func url(_ name: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Templates")
    }

    static func data(_ name: String) throws -> Data {
        guard let url = url(name) else { throw BookExport.Problem.missingTemplate(name) }
        return try Data(contentsOf: url)
    }
}

/// Writes a book as a file with Zadur's own means: on iPad and iPhone there is no Pandoc and no
/// Typst. Same rules and same look as the Mac's export (DESIGN.md §11).
public enum BookExport {
    public enum Problem: LocalizedError {
        case missingTemplate(String), cannotWrite(String), notHere(ExportFormat)

        public var errorDescription: String? {
            switch self {
            case .missingTemplate(let name): "Die Vorlage „\(name)“ fehlt in Zadur."
            case .cannotWrite(let name): "„\(name)“ ließ sich nicht schreiben."
            case .notHere(let format): "\(format.label) gibt es nur auf dem Mac."
            }
        }
    }

    /// Everything but OpenDocument; LibreOffice opens the Word file too.
    public static let formats: [ExportFormat] = [.pdfManuscript, .pdfBook, .epub, .docx, .markdown]

    /// Replaces `file` if it's there.
    public static func write(_ content: BookContent, options: ExportOptions, stamp: ExportStamp, to file: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        do {
            switch options.format {
            case .markdown:
                try Data(CombinedMarkdown.build(content, options: options, stamp: stamp).utf8).write(to: file)
            case .epub:
                try EPUBWriter(content, BookDocument(content, options: options, stamp: stamp)).write(to: file)
            case .docx:
                try WordWriter(BookDocument(content, options: options, stamp: stamp)).write(to: file)
            case .pdfBook, .pdfManuscript:
                try BookTypesetter(BookDocument(content, options: options, stamp: stamp), design: options.format == .pdfBook ? .book : .manuscript,
                                   cover: options.format == .pdfBook ? CoverFile.url(in: content.folder, manifest: content.manifest) : nil)
                    .write(to: file)
            case .odt:
                throw Problem.notHere(.odt)
            }
        } catch {
            try? fm.removeItem(at: file)  // never half a book
            throw error
        }
    }
}
