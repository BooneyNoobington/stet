import Foundation

/// What "Anführungszeichen angleichen" would change in a book, for the question both apps ask
/// first: the marks that aren't in the book's style yet (straight ones from imported or pasted
/// text, or another style).
public struct QuoteConversion: Equatable, Sendable {
    public let style: QuoteStyle
    public let marks: Int
    public let scenes: Int
    /// Asked right after the style was changed (then "no" keeps the text as it is).
    public let afterChange: Bool

    /// Nil if every mark in `texts` is in the style already.
    public init?(style: QuoteStyle, texts: [String], afterChange: Bool) {
        let changes = texts.map { Self.converted($0, to: style).count }.filter { $0 > 0 }
        guard !changes.isEmpty else { return nil }
        self.style = style
        marks = changes.reduce(0, +)
        scenes = changes.count
        self.afterChange = afterChange
    }

    /// A text with its quotation marks in `style`, and how many changed.
    public static func converted(_ text: String, to style: QuoteStyle) -> (text: String, count: Int) {
        let result = Typography.quotes(text, style: style)
        return (result, Typography.changes(from: text, to: result))
    }

    public var question: String { "Anführungszeichen im Buch als \(style.sample) setzen?" }

    public var explanation: String {
        "\(marks.formatted()) Anführungszeichen in \(Self.place(scenes)) sehen noch anders aus: gerade (\" und ') aus importiertem oder eingefügtem Text, oder solche in einem anderen Stil. Der Stand davor bleibt als Schnappschuss im Verlauf."
    }

    /// The button that keeps the text as it is.
    public var declining: String { afterChange ? "Nur beim Tippen" : "Abbrechen" }

    public static func done(marks: Int, scenes: Int) -> String {
        "\(marks.formatted()) Anführungszeichen in \(place(scenes)) angeglichen. Der Stand davor ist als Schnappschuss im Verlauf."
    }

    public static func nothingToDo(_ style: QuoteStyle) -> String { "Alle Anführungszeichen im Buch sind schon \(style.sample)" }

    private static func place(_ scenes: Int) -> String { scenes == 1 ? "einer Szene" : "\(scenes) Szenen" }
}
