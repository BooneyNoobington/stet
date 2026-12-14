import Foundation

// A small type that Manifest.swift needs. In ZadurCore it lives in Typography.swift (`QuoteStyle`),
// which also extends `Book`, which runs the git program and can't exist on iOS. A real Zadur
// mobile would move it into a portable file shared with the Mac, as WikiModel.swift is (see
// docs/mobile-spike.md); for the spike it is copied, reduced to what Manifest uses.

/// A book's quotation marks. (Copy of ZadurCore's `QuoteStyle`, without the typing rules.)
public enum QuoteStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case guillemets, de, en

    public var id: String { rawValue }

    public static func standard(forLanguage language: String) -> QuoteStyle {
        language.lowercased().hasPrefix("en") ? .en : .guillemets
    }
}
