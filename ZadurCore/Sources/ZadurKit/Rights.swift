import Foundation

/// The licences Zadur offers for a book, and the words an imprint uses for a book's rights
/// (Crea §3.3). A book without a licence keeps all rights; any other SPDX expression is shown
/// as written.
public enum BookLicense {
    public struct Known: Identifiable, Equatable {
        /// The SPDX identifier, as `license` in manuscript.yaml holds it.
        public let id: String
        /// "CC BY-SA 4.0"
        public let short: String
        /// What it allows, in a few words: "Namensnennung, Weitergabe unter gleichen Bedingungen".
        public let german: String
        let english: String
        let path: String

        /// The licence deed: the page that explains it, in German for German books.
        public func url(language: String) -> URL {
            URL(string: "https://creativecommons.org/\(path)" + (BookLicense.isGerman(language) ? "deed.de" : ""))!
        }

        public var isPublicDomain: Bool { id == "CC0-1.0" }
    }

    /// Creative Commons 4.0 and CC0: the licences writers publish books under.
    public static let known: [Known] = [
        Known(id: "CC-BY-4.0", short: "CC BY 4.0", german: "Namensnennung",
              english: "Attribution", path: "licenses/by/4.0/"),
        Known(id: "CC-BY-SA-4.0", short: "CC BY-SA 4.0", german: "Namensnennung, Weitergabe unter gleichen Bedingungen",
              english: "Attribution-ShareAlike", path: "licenses/by-sa/4.0/"),
        Known(id: "CC-BY-ND-4.0", short: "CC BY-ND 4.0", german: "Namensnennung, keine Bearbeitungen",
              english: "Attribution-NoDerivatives", path: "licenses/by-nd/4.0/"),
        Known(id: "CC-BY-NC-4.0", short: "CC BY-NC 4.0", german: "Namensnennung, nicht kommerziell",
              english: "Attribution-NonCommercial", path: "licenses/by-nc/4.0/"),
        Known(id: "CC-BY-NC-SA-4.0", short: "CC BY-NC-SA 4.0", german: "Namensnennung, nicht kommerziell, Weitergabe unter gleichen Bedingungen",
              english: "Attribution-NonCommercial-ShareAlike", path: "licenses/by-nc-sa/4.0/"),
        Known(id: "CC-BY-NC-ND-4.0", short: "CC BY-NC-ND 4.0", german: "Namensnennung, nicht kommerziell, keine Bearbeitungen",
              english: "Attribution-NonCommercial-NoDerivatives", path: "licenses/by-nc-nd/4.0/"),
        Known(id: "CC0-1.0", short: "CC0 1.0", german: "gemeinfrei",
              english: "public domain", path: "publicdomain/zero/1.0/"),
    ]

    public static func known(_ id: String?) -> Known? {
        guard let id else { return nil }
        return known.first { $0.id.caseInsensitiveCompare(id.trimmingCharacters(in: .whitespaces)) == .orderedSame }
    }

    /// For menus: "CC BY-SA 4.0", the expression as written, or "Alle Rechte vorbehalten".
    public static func label(_ id: String?) -> String {
        guard let id else { return "Alle Rechte vorbehalten" }
        return known(id)?.short ?? id
    }

    /// The imprint's line about the licence, in the book's language (German or English).
    /// `link`: with the deed's address as a Markdown autolink.
    public static func statement(_ id: String?, language: String, link: Bool = true) -> String {
        let german = isGerman(language)
        guard let id else { return german ? "Alle Rechte vorbehalten." : "All rights reserved." }
        guard let license = known(id) else { return (german ? "Lizenz: " : "License: ") + id }
        let address = license.url(language: language).absoluteString
        let tail = link ? ": <\(address)>" : ": \(address)"
        if license.isPublicDomain {
            return (german ? "Gemeinfrei nach \(license.short)" : "Dedicated to the public domain under \(license.short)") + tail
        }
        return (german ? "Lizenz: \(license.short) (\(license.german))" : "License: \(license.short) (\(license.english))") + tail
    }

    static func isGerman(_ language: String) -> Bool { language.lowercased().hasPrefix("de") }
}

extension Manifest {
    /// The copyright statement for the imprint: `rights` as written, or "© year authors" with
    /// the book's `year`, else `fallbackYear` (the year of the export).
    public func rightsStatement(fallbackYear: Int) -> String {
        if let rights, !rights.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return rights.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let names = authors.filter { !$0.isEmpty }.joined(separator: ", ")
        return "© \(year ?? fallbackYear)" + (names.isEmpty ? "" : " \(names)")
    }
}
