import Foundation
import ZadurCore

// BookMaker sample <dir>                 ZadurCore's sample book ("Ein Sommer am See")
// BookMaker large <dir> [words] [versions] [vocabulary]
//                                        a synthetic book (default 200,000 words, 40 versions; with a
//                                        vocabulary size, made-up words that compress about like prose)
// BookMaker log <dir> [n]                the last versions as the Mac sees them (subject, trailers)
// BookMaker edit <dir> <text> [n]        appends <text> to scene n (default: the first), saves a version, pushes
// BookMaker merges <dir> [n]             books two sides went on writing, and the Mac's merge of them (n random ones)
// BookMaker signed <dir>                 a book signed and stamped here, for Zadur mobile to check and go on with
// BookMaker check-signed <dir>           what the Mac's tools say about it afterwards

let arguments = CommandLine.arguments.dropFirst().map { $0 }
guard arguments.count >= 2 else {
    print("BookMaker sample|large|log|edit|merges|signed|check-signed <dir> …")
    exit(2)
}
let url = URL(fileURLWithPath: arguments[1])

/// A fixed sequence of pseudo-random numbers, so the large book is the same every time.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

var vocabulary = """
der die das und sie er es nicht ein eine im am See Haus Wasser Licht Abend Morgen Steg Boot Wind Regen \
Lene Vater Mutter Fischer Garten Fenster Tür Zimmer Treppe Küche Brief Schlüssel Koffer Bus Straße Dorf \
sah hörte ging kam stand saß lag dachte wusste sagte fragte lachte schwieg wartete öffnete schloss nahm \
langsam leise plötzlich wieder noch schon immer nie kaum fast ganz lange dann später damals heute jetzt \
dunkel hell kalt warm still laut alt neu klein groß schwer leicht müde wach fremd vertraut grau blau gelb \
über unter neben hinter vor zwischen durch gegen ohne mit nach bei aus von zu auf in an \
Sommer Herbst Winter Jahre Stunden Sekunden Gewitter Donner Blitz Ufer Schilf Vogel Ruf Name Stimme Hand \
Gesicht Augen Schritte Atem Erinnerung Geschichte Bild Foto Kamera Läden Wagen Himmel Wolken Nacht Mond
""".split(whereSeparator: \.isWhitespace).map(String.init)

func paragraph(_ rng: inout SplitMix) -> String {
    (0..<Int.random(in: 3...6, using: &rng)).map { _ in
        var words = (0..<Int.random(in: 7...16, using: &rng)).map { _ in vocabulary.randomElement(using: &rng)! }
        words[0] = words[0].prefix(1).uppercased() + words[0].dropFirst()
        return words.joined(separator: " ") + [".", ".", ".", "?", "!"].randomElement(using: &rng)!
    }.joined(separator: " ")
}

/// Made-up words from German-looking syllables: text that compresses about like real prose
/// (the short list above compresses far better than any novel).
func madeUpVocabulary(_ size: Int) -> [String] {
    var rng = SplitMix(state: 7)
    let onsets = ["b", "d", "f", "g", "h", "k", "l", "m", "n", "p", "r", "s", "t", "w", "z", "sch", "st", "br", "gr", "kl", "tr", "fl"]
    let vowels = ["a", "e", "i", "o", "u", "ä", "ö", "ü", "ei", "au", "ie"]
    let codas = ["", "", "n", "r", "s", "t", "ch", "ng", "ll", "nd", "rt", "ss"]
    var words = Set<String>()
    while words.count < size {
        let syllables = [1, 2, 2, 3, 3, 4].randomElement(using: &rng)!
        words.insert((0..<syllables).map { _ in onsets.randomElement(using: &rng)! + vowels.randomElement(using: &rng)! + codas.randomElement(using: &rng)! }.joined())
    }
    return words.sorted()
}

func makeLarge(words target: Int, versions: Int) async throws {
    var rng = SplitMix(state: 42)
    let book = try await Book.create(at: url, title: "Der lange Sommer", author: "Zadur Test")
    let starter = book.manifest.sceneIDs
    let (partCount, chaptersPerPart, scenesPerChapter) = (3, 10, 5)
    let sceneCount = partCount * chaptersPerPart * scenesPerChapter
    let perScene = target / sceneCount

    // Every scene's final text, in paragraphs of about 60 words.
    var used = book.manifest.allIDs
    var texts: [(id: String, title: String, paragraphs: [String])] = []
    var parts: [Part] = []
    for p in 1...partCount {
        var chapters: [Chapter] = []
        for c in 1...chaptersPerPart {
            var ids: [String] = []
            for s in 1...scenesPerChapter {
                let id = ZadurID.make(avoiding: used); used.insert(id); ids.append(id)
                var paragraphs: [String] = [], count = 0
                while count < perScene {
                    let text = paragraph(&rng)
                    count += TextStats.words(in: text)
                    paragraphs.append(text)
                }
                texts.append((id, "Szene \(p).\(c).\(s)", paragraphs))
            }
            let chapterID = ZadurID.make(prefix: "c", avoiding: used); used.insert(chapterID)
            chapters.append(Chapter(id: chapterID, title: "Kapitel \((p - 1) * chaptersPerPart + c)", sceneIDs: ids))
        }
        let partID = ZadurID.make(prefix: "p", avoiding: used); used.insert(partID)
        parts.append(Part(id: partID, title: "Teil \(p)", chapters: chapters))
    }

    // First version: 60 % of every scene. Then `versions` versions that add the rest, a few scenes each.
    func write(_ index: Int, upTo count: Int) throws {
        let text = texts[index]
        try book.writeScene(SceneFile(id: text.id, body: text.paragraphs.prefix(count).joined(separator: "\n\n") + "\n", title: text.title))
    }
    var written = texts.map { Int(Double($0.paragraphs.count) * 0.6) }
    for index in texts.indices { try write(index, upTo: written[index]) }
    try book.updateManifest { $0.structure = parts.map { .part($0) } }
    for id in starter { try? FileManager.default.removeItem(at: book.sceneURL(id)) }
    _ = try await book.saveVersion(activeMinutes: 600, subject: "Erste Fassung")

    var cursor = 0
    for version in 1...versions {
        let remaining = versions - version + 1
        let missing = texts.indices.reduce(0) { $0 + texts[$1].paragraphs.count - written[$1] }
        var budget = (missing + remaining - 1) / remaining
        while budget > 0, missing > 0 {
            let index = cursor % texts.count
            cursor += 1
            let add = min(texts[index].paragraphs.count - written[index], max(1, budget))
            guard add > 0 else { continue }
            written[index] += add
            budget -= add
            try write(index, upTo: written[index])
        }
        _ = try await book.saveVersion(activeMinutes: 20 + version % 40)
    }
    print("\(book.manifest.sceneIDs.count) Szenen, \(book.totalWords()) Wörter, \(versions + 2) Versionen")
}

switch arguments[0] {
case "sample":
    let book = try await SampleBook.create(at: url)
    print("\(book.manifest.title): \(book.manifest.sceneIDs.count) Szenen, \(book.totalWords()) Wörter")
case "large":
    if arguments.count > 4 { vocabulary = madeUpVocabulary(Int(arguments[4])!) }
    try await makeLarge(words: arguments.count > 2 ? Int(arguments[2])! : 200_000, versions: arguments.count > 3 ? Int(arguments[3])! : 40)
case "log":
    let book = try Book(url: url)
    for commit in try await book.git.log(limit: arguments.count > 2 ? Int(arguments[2])! : 5) {
        let trailers = commit.trailers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        print("\(commit.shortHash) \(commit.author) | \(commit.subject) | \(trailers)")
    }
case "edit":
    let book = try Book(url: url)
    let id = book.manifest.sceneIDs[arguments.count > 3 ? Int(arguments[3])! : 0]
    var scene = try book.readScene(id)
    scene.body += (scene.body.hasSuffix("\n") ? "" : "\n") + arguments[2] + "\n\n"
    try book.writeScene(scene)
    let saved = try await book.saveVersion(activeMinutes: 3)
    try await book.git.run(["push", "--quiet", "origin", "HEAD"])
    print("\(saved?.commit.prefix(7) ?? "-") \(saved?.subject ?? "nichts")")
case "signed":
    try await makeSignedBook(in: url)

case "check-signed":
    try await checkSignedBook(in: url)

case "merges":
    try await MergeCaseMaker(folder: url).makeAll(random: arguments.count > 2 ? Int(arguments[2])! : 50)
default:
    print("unbekannt: \(arguments[0])")
    exit(2)
}
