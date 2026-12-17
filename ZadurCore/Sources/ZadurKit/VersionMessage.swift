import Foundation

/// The message of a new version, as both apps write it: a subject such as
/// `Bearbeitet: „Am Steg“ · +12 Wörter`, then the `Crea-` trailers (`Crea-Words`,
/// `Crea-Words-Delta`, `Crea-Active-Minutes`, `Crea-Scenes`). The Mac's `Book.saveVersion` and
/// Zadur mobile's `MobileBook.saveVersion` both make it here, so neither can tell the other's
/// versions from its own. Reading the last version is theirs: the git program on the Mac,
/// libgit2 on the device.
public struct VersionMessage: Equatable {
    public static let feedbackFolder = "feedback"
    public static let signersFolder = "signers"

    public var subject: String
    public var trailers: [String]
    public var wordsDelta: Int

    /// The whole message, as git stores it.
    public var text: String { subject + "\n\n" + trailers.joined(separator: "\n") + "\n" }

    /// Of the paths that changed, those whose last version the message compares with: the
    /// manifest (structure or only the word list?) and the scenes (titles and words).
    public static func comparedPaths(_ changed: [String]) -> [String] {
        Set(changed).sorted().filter { $0 == Manifest.fileName || sceneID(ofPath: $0) != nil }
    }

    /// - Parameters:
    ///   - changed: the paths that differ from the last version.
    ///   - manifest: the book's manifest now.
    ///   - before: of `comparedPaths(changed)`, those the last version has, with their contents.
    ///   - scene: a scene as it is now; nil if its file is gone.
    ///   - totalWords: the book's words now.
    ///   - customSubject: replaces the description of what changed; the word delta is still added.
    public init(
        changed: [String], manifest: Manifest, before: [String: Data], scene: (String) -> SceneFile?,
        totalWords: Int, activeMinutes: Int? = nil, subject customSubject: String? = nil, extraTrailers: [String] = []
    ) {
        var edited: [String] = [], added: [String] = [], removed: [String] = []
        var delta = 0
        var structureChanged = false, feedbackChanged = false, wikiChanged = false
        var signersChanged = false, wordsChanged = false
        var touchedScenes: [String] = []

        for path in Set(changed).sorted() {
            if path == Manifest.fileName {
                // Only the spelling word list changed? Then say so instead of "Struktur geändert".
                let last = before[path].flatMap { try? Manifest.parse(String(decoding: $0, as: UTF8.self)) }
                var comparable = manifest
                comparable.words = last?.words
                if let last, comparable == last { wordsChanged = true } else { structureChanged = true }
                continue
            }
            if path.hasPrefix(Self.feedbackFolder + "/") { feedbackChanged = true; continue }
            if path.hasPrefix(WikiEntry.folder + "/") { wikiChanged = true; continue }
            if path.hasPrefix(Self.signersFolder + "/") { signersChanged = true; continue }
            guard let id = Self.sceneID(ofPath: path) else { continue }
            touchedScenes.append(id)

            let last = before[path].map { SceneFile.parse(id: id, text: String(decoding: $0, as: UTF8.self)) }
            let now = scene(id)
            delta += (now.map { TextStats.words(in: $0.body) } ?? 0) - (last.map { TextStats.words(in: $0.body) } ?? 0)
            switch (last, now) {
            case (nil, let now?): added.append(now.displayTitle)
            case (let last?, nil): removed.append(last.displayTitle)
            case (_, let now?): edited.append(now.displayTitle)
            default: break
            }
        }

        var parts: [String] = []
        if !edited.isEmpty { parts.append("Bearbeitet: " + Self.list(edited)) }
        if !added.isEmpty { parts.append("Neu: " + Self.list(added)) }
        if !removed.isEmpty { parts.append("Entfernt: " + Self.list(removed)) }
        if structureChanged { parts.append("Struktur geändert") }
        if feedbackChanged { parts.append("Feedback") }
        if wikiChanged { parts.append("Wiki") }
        if signersChanged { parts.append("Signatur-Schlüssel") }
        if wordsChanged { parts.append("Wörterbuch") }
        if parts.isEmpty { parts.append("Sonstige Änderungen") }
        if let customSubject { parts = [customSubject] }
        if delta != 0 { parts.append(Self.signed(delta) + " Wörter") }

        var trailers = ["Crea-Words: \(totalWords)", "Crea-Words-Delta: \(Self.signed(delta))"]
        if let activeMinutes, activeMinutes > 0 { trailers.append("Crea-Active-Minutes: \(activeMinutes)") }
        if !touchedScenes.isEmpty { trailers.append("Crea-Scenes: \(touchedScenes.joined(separator: ","))") }
        trailers += extraTrailers

        subject = parts.joined(separator: " · ")
        self.trailers = trailers
        wordsDelta = delta
    }

    /// `scenes/<id>.md` → `<id>`.
    static func sceneID(ofPath path: String) -> String? {
        let folder = SceneFile.folder + "/"
        guard path.hasPrefix(folder), path.hasSuffix(".md") else { return nil }
        return String(path.dropFirst(folder.count).dropLast(3))
    }

    /// Titles in German quotes, separated by commas; more than three as „A“, „B“ und 3 weitere.
    public static func list(_ titles: [String]) -> String {
        let quoted = titles.map { "„\($0)“" }
        guard quoted.count > 3 else { return quoted.joined(separator: ", ") }
        return quoted.prefix(2).joined(separator: ", ") + " und \(quoted.count - 2) weitere"
    }

    public static func signed(_ n: Int) -> String { n > 0 ? "+\(n)" : "\(n)" }

    /// The version that completes adopting a whole experiment: both histories as parents.
    public static func adopted(experiment name: String, branch: String, tip: String, words: Int) -> String {
        "Experiment „\(name)“ übernommen\n\nCrea-Words: \(words)\nCrea-Adopted-From: \(branch) \(tip)\n"
    }

    /// The version that merges the server's main version (`upstream`, e.g. `origin/main`) with this one's.
    public static func merged(upstream: String, tip: String, words: Int) -> String {
        "Mit dem Server zusammengeführt\n\nCrea-Words: \(words)\nCrea-Merged-From: \(upstream) \(tip)\n"
    }
}
