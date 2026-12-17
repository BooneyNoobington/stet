import Foundation

/// The book's cover image: `assets/cover.jpg` (or `.png`), named in the manifest. It is the
/// first page of the PDF book, the ePUB's cover and the book's icon in Finder. The file itself
/// is written by `CoverFile`, which Zadur mobile shares.
extension Book {
    static let coverFormats = CoverFile.formats
    static let coverMaxPixels = CoverFile.maxPixels

    public var coverURL: URL? { CoverFile.url(in: url, manifest: manifest) }

    /// Makes `image` the cover. The previous cover file goes (it stays in the history).
    public func setCover(from image: URL) throws {
        let path = try CoverFile.write(image, into: url, replacing: coverURL)
        try updateManifest { $0.cover = path }
        touchPackage()
    }

    public func removeCover() throws {
        if let old = coverURL { try FileManager.default.removeItem(at: old) }
        try updateManifest { $0.cover = nil }
        touchPackage()
    }

    /// Finder (and Quick Look) notice a changed icon by the package's date.
    private func touchPackage() {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    static func pixelSize(of image: URL) -> CGSize? { CoverFile.pixelSize(of: image) }
    static func jpeg(from image: URL) throws -> Data { try CoverFile.jpeg(from: image) }
}
