import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The book's cover file, `assets/cover.jpg` or `.png`, named in the manifest's `cover`. Apart
/// from how a book is opened, so the Mac's `Book` and Zadur mobile's book write it the same way.
public enum CoverFile {
    /// Formats every place the cover shows can read as they are; others (HEIC from an iPhone,
    /// TIFF, WebP …) become JPEG.
    public static let formats: Set<String> = ["jpg", "jpeg", "png"]
    /// Bigger images are scaled down to this many pixels on the long side (plenty for print).
    public static let maxPixels = 4000

    /// The cover `manifest` names in the book at `book`, if its file is there.
    public static func url(in book: URL, manifest: Manifest) -> URL? {
        manifest.cover.map { book.appendingPathComponent($0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Writes `image` as the cover of the book at `book` and removes `old` if that was another
    /// file (it stays in the history). Returns the path for the manifest's `cover`.
    public static func write(_ image: URL, into book: URL, replacing old: URL?) throws -> String {
        let fm = FileManager.default
        let assets = book.appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        let ext = image.pathExtension.lowercased()
        let data: Data
        let name: String
        if formats.contains(ext), let size = pixelSize(of: image), max(size.width, size.height) <= CGFloat(maxPixels) {
            data = try withoutLocation(image) ?? Data(contentsOf: image)
            name = ext == "png" ? "cover.png" : "cover.jpg"
        } else {
            data = try jpeg(from: image)
            name = "cover.jpg"
        }
        let target = assets.appendingPathComponent(name)
        if let old, old.standardizedFileURL.path != target.standardizedFileURL.path { try? fm.removeItem(at: old) }
        try data.write(to: target, options: .atomic)
        return "assets/\(name)"
    }

    /// A photo may say where it was taken; the cover travels with the book to the server and
    /// to everyone who reads it, so that goes, with the camera's other notes. Lossless: the
    /// picture stays as it is. Nil for a picture without a location, which is copied as it is.
    static func withoutLocation(_ image: URL) throws -> Data? {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil), let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyGPSDictionary] != nil
        else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil),
              CGImageDestinationCopyImageSource(destination, source, [kCGImageMetadataShouldExcludeGPS: true] as CFDictionary, nil)
        else { throw CoverError.unreadable(image.lastPathComponent) }
        return data as Data
    }

    public static func pixelSize(of image: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The image upright (a photo's orientation applied) and at most `maxPixels` on its long
    /// side; for showing a cover small, pass a smaller `maxPixels`.
    public static func image(from image: URL, maxPixels: Int = maxPixels) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The image as JPEG, upright and at most `maxPixels`, without the camera's notes (where it
    /// was taken …).
    public static func jpeg(from image: URL, maxPixels: Int = maxPixels) throws -> Data {
        guard let picture = Self.image(from: image, maxPixels: maxPixels) else { throw CoverError.unreadable(image.lastPathComponent) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CoverError.unreadable(image.lastPathComponent)
        }
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CoverError.unreadable(image.lastPathComponent) }
        return data as Data
    }
}

public enum CoverError: LocalizedError {
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): "„\(name)“ ist kein Bild, das Zadur lesen kann."
        }
    }
}
