import ImageIO
import SwiftUI
#if canImport(ZadurCore)
import ZadurCore
#endif

// MARK: - The shelf, shared by the Mac's start screen and Zadur mobile's library
//
// Zadur mobile compiles this file into itself (project.yml), as it does with ZadurCore's files;
// so it uses nothing but SwiftUI, ImageIO and `CoverFile`.

/// What the shelf needs to know about a book.
protocol ShelfBook {
    /// From the manifest; the folder's name if that can't be read.
    var title: String { get }
    var authors: [String] { get }
    var coverURL: URL? { get }
    /// The cover file's date, so the shelf notices a new cover with the same name.
    var coverDate: Date? { get }
}

/// One shelf: the books stand on a thin board, their titles below it, like labels.
struct Shelf<Item: Hashable, Place: View, Caption: View>: View {
    let items: [Item]
    let coverWidth: CGFloat
    let spacing: CGFloat
    @ViewBuilder let place: (Item) -> Place
    @ViewBuilder let caption: (Item) -> Caption

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(items, id: \.self) { place($0).frame(width: coverWidth) }
            }
            .padding(.horizontal, 4)
            Board()
            HStack(alignment: .top, spacing: spacing) {
                ForEach(items, id: \.self) { caption($0).frame(width: coverWidth, alignment: .leading) }
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
    }

    /// A hairline with a soft shadow under it: just enough to see a shelf.
    private struct Board: View {
        var body: some View {
            VStack(spacing: 0) {
                Rectangle().fill(Color.primary.opacity(0.16)).frame(height: 1)
                LinearGradient(colors: [Color.primary.opacity(0.07), .clear], startPoint: .top, endPoint: .bottom).frame(height: 7)
            }
        }
    }
}

/// The places at the end of the shelf: a dashed outline where a book would stand.
struct EmptyPlace: View {
    let systemImage: String
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.05)))
                .overlay { Image(systemName: systemImage).font(.system(size: width * 0.2, weight: .light)).foregroundStyle(.tint) }
                .frame(width: width, height: width / CoverImages.titlePageAspect)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - A book's cover

/// The cover, or a drawn title page when the book has none, with a hint of a spine on the left.
/// A cover keeps its own shape (within reason), so books of different heights stand side by side.
struct BookCover<Book: ShelfBook>: View {
    let book: Book
    let width: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var picture: CoverImages.Picture?

    private var aspect: CGFloat {
        guard book.coverURL != nil, let picture else { return CoverImages.titlePageAspect }
        return CoverImages.shownAspect(picture.aspect)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let picture, book.coverURL != nil {
                Image(decorative: picture.image, scale: displayScale).resizable().interpolation(.high).scaledToFill()
            } else if book.coverURL == nil {
                TitlePage(title: book.title, author: book.authors.first)
            } else {
                Color.secondary.opacity(0.12)
            }
            Spine()
        }
        .frame(width: width, height: width / aspect)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 1.5, bottomLeadingRadius: 1.5, bottomTrailingRadius: 4, topTrailingRadius: 4))
        .overlay {
            UnevenRoundedRectangle(topLeadingRadius: 1.5, bottomLeadingRadius: 1.5, bottomTrailingRadius: 4, topTrailingRadius: 4)
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.10), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.13), radius: 7, x: 2, y: 4)
        // Read again when the place changes (turning the iPad, a wider window, another number of
        // books in a row).
        .task(id: "\(book.coverURL?.path ?? "")|\(book.coverDate?.timeIntervalSince1970 ?? 0)|\(CoverImages.pixels(width, displayScale))") {
            picture = await CoverImages.picture(book.coverURL, date: book.coverDate, width: width, scale: displayScale)
        }
    }

    /// Where the cover bends at the spine: a faint shadow and a highlight along the left edge.
    private struct Spine: View {
        var body: some View {
            GeometryReader { geometry in
                let w = geometry.size.width
                HStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .black.opacity(0.16), location: 0), .init(color: .white.opacity(0.12), location: 0.45),
                                           .init(color: .black.opacity(0.06), location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: max(3, w * 0.07))
                    Spacer(minLength: 0)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// The title page Finder shows on the Mac for a book without a cover (`ZadurArtwork`): the
/// title in a serif, the author in italics and Zadur's oxblood cursor, on paper. The paper's
/// tint comes from the title, so every device shows a book in the same colour, and a shelf of
/// new books isn't a row of the same blank.
struct TitlePage: View {
    let title: String
    let author: String?

    private static let ink = Color(red: 0.125, green: 0.105, blue: 0.085)
    private static let mutedInk = Color(red: 0.42, green: 0.39, blue: 0.35)
    private static let accent = Color(red: 0.655, green: 0.055, blue: 0.055)

    /// Paper: Zadur's own first, then a few quiet ones (sage, blue-grey, clay, lavender, ochre).
    static let papers: [(top: Color, bottom: Color)] = [
        (Color(red: 0.988, green: 0.949, blue: 0.898), Color(red: 0.957, green: 0.882, blue: 0.788)),
        (Color(red: 0.929, green: 0.945, blue: 0.906), Color(red: 0.843, green: 0.875, blue: 0.796)),
        (Color(red: 0.918, green: 0.937, blue: 0.953), Color(red: 0.812, green: 0.851, blue: 0.890)),
        (Color(red: 0.976, green: 0.929, blue: 0.914), Color(red: 0.918, green: 0.827, blue: 0.796)),
        (Color(red: 0.937, green: 0.929, blue: 0.957), Color(red: 0.855, green: 0.839, blue: 0.894)),
        (Color(red: 0.984, green: 0.949, blue: 0.867), Color(red: 0.929, green: 0.859, blue: 0.698)),
    ]

    /// The same paper for the same title, on every device and every start (FNV-1a, not Swift's
    /// `hashValue`, which changes from start to start).
    static func paperIndex(for title: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in title.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Int(hash % UInt32(papers.count))
    }

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            let paper = Self.papers[Self.paperIndex(for: title)]
            ZStack(alignment: .top) {
                LinearGradient(colors: [paper.top, paper.bottom], startPoint: .top, endPoint: .bottom)
                VStack(spacing: w * 0.06) {
                    Text(title)
                        .font(.system(size: w * 0.095, weight: .medium, design: .serif))
                        .foregroundStyle(Self.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .minimumScaleFactor(0.5)
                    if let author, !author.isEmpty {
                        Text(author)
                            .font(.system(size: w * 0.05, design: .serif).italic())
                            .foregroundStyle(Self.mutedInk)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
                .frame(width: w * 0.76)
                .padding(.top, h * 0.30)
                Rectangle()
                    .fill(Self.accent)
                    .frame(width: max(1, w * 0.11 * 0.0875), height: w * 0.11)
                    .position(x: w / 2, y: h * 0.91 - w * 0.055)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Covers, read for the place they have on the shelf and kept while the app runs (one size per
/// cover). A cover fills its place, cut at the sides or at the top and bottom where its shape
/// differs, so it's read with at least as many pixels as the place has on this screen, across and
/// down, and never with more than the picture has: sharp on an iPhone (3 pixels to the point), on
/// an iPad and a Retina Mac (2), whatever the picture's shape.
@MainActor
enum CoverImages {
    struct Picture {
        let image: CGImage
        var aspect: CGFloat { CGFloat(image.width) / CGFloat(max(1, image.height)) }
    }

    /// The PDF book's page, 13.5 × 21 cm: the shape of a drawn title page and of an empty place.
    nonisolated static let titlePageAspect: CGFloat = 13.5 / 21

    private static var cache: [URL: (date: Date?, pixels: Int, picture: Picture)] = [:]

    /// The shape a cover gets on the shelf: its own, within limits, so books of different heights
    /// stand side by side.
    nonisolated static func shownAspect(_ aspect: CGFloat) -> CGFloat { min(0.8, max(0.55, aspect)) }

    /// A place's width in pixels.
    nonisolated static func pixels(_ width: CGFloat, _ scale: CGFloat) -> Int { Int((width * scale).rounded(.up)) }

    /// The cover for a place `width` points wide, on a screen with `scale` pixels to the point.
    static func picture(_ url: URL?, date: Date?, width: CGFloat, scale: CGFloat) async -> Picture? {
        guard let url, width > 0 else { return nil }
        let across = Self.pixels(width, scale)
        if let cached = cache[url], cached.date == date, cached.pixels == across { return cached.picture }
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let longSide = longSide(of: url, filling: CGFloat(across)) else { return nil }
            return CoverFile.image(from: url, maxPixels: longSide)
        }.value
        guard let image else { return nil }
        let picture = Picture(image: image)
        cache[url] = (date, across, picture)
        return picture
    }

    /// How many pixels the long side of the picture at `url` needs to fill a place `width` pixels
    /// wide and as high as `shownAspect` makes it; at most as many as the picture has. Read from
    /// the file's header, the picture itself isn't decoded for it.
    nonisolated static func longSide(of url: URL, filling width: CGFloat) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let stored = properties[kCGImagePropertyPixelWidth] as? Int, let storedHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              stored > 0, storedHeight > 0
        else { return nil }
        // A photo turned a quarter (orientations 5 to 8) has width and height swapped once upright.
        let turned = (properties[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        let across = CGFloat(turned ? storedHeight : stored), down = CGFloat(turned ? stored : storedHeight)
        let height = width / shownAspect(across / down)
        let fill = max(width / across, height / down)
        let long = max(across, down)
        return Int(min(long, (long * fill).rounded(.up)))
    }
}
