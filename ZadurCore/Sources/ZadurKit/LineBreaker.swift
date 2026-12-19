import CoreText
import Foundation

/// Breaks paragraphs into lines, with CoreText's fonts and hyphenation on the Mac as on iPad and
/// iPhone.
///
/// Justified text gets its breaks for the whole paragraph at once (after Knuth and Plass, as TeX
/// and Typst do): the ones with the least uneven spaces overall, rather than filling line after
/// line. That needs far fewer hyphens, and hardly ever two in a row.
struct LineBreaker {
    enum Alignment { case justified, left, centred, right }

    /// One line, ready to draw; `x` from the left edge of its column.
    struct Line {
        let text: CTLine
        let x: CGFloat
        /// How far its spaces are stretched (0.5: half a space more); for checks.
        var stretch: CGFloat = 0
        var endsInHyphen = false
    }

    /// Nil if this system can't hyphenate the language: then words stay whole.
    private let hyphenation: CFLocale?

    init(language: String) {
        // "de-AT" or a language's own form; its plain code else.
        let candidates = [language.replacingOccurrences(of: "-", with: "_"), String(language.prefix { $0 != "-" })]
        hyphenation = candidates.map { Locale(identifier: $0) as CFLocale }.first { CFStringIsHyphenationAvailableForLocale($0) }
    }

    /// `text` may hold line breaks of its own ("\n"): each piece is set by itself.
    func lines(_ text: NSAttributedString, width: CGFloat, indent: CGFloat = 0, alignment: Alignment, hyphenate: Bool = true, balanced: Bool = false) -> [Line] {
        let string = text.string as NSString
        var result: [Line] = [], start = 0
        while start <= string.length {
            let found = string.range(of: "\n", range: NSRange(location: start, length: string.length - start))
            let end = found.location == NSNotFound ? string.length : found.location
            let piece = Self.trimmed(text.attributedSubstring(from: NSRange(location: start, length: end - start)))
            if piece.length > 0 {
                result += set(piece, width: width, indent: result.isEmpty ? indent : 0, alignment: alignment, hyphenate: hyphenate, balanced: balanced)
            } else if found.location != NSNotFound, !result.isEmpty {
                result.append(Line(text: CTLineCreateWithAttributedString(NSAttributedString(string: "")), x: 0))
            }
            guard found.location != NSNotFound else { break }
            start = end + 1
        }
        return result
    }

    private static func trimmed(_ text: NSAttributedString) -> NSAttributedString {
        let string = text.string as NSString
        var from = 0, to = string.length
        while from < to, string.character(at: from) == 0x20 { from += 1 }
        while to > from, string.character(at: to - 1) == 0x20 { to -= 1 }
        return from == 0 && to == string.length ? text : text.attributedSubstring(from: NSRange(location: from, length: to - from))
    }

    static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

    // MARK: One paragraph

    /// Where a line may end: its text up to `end`, the next line from `next`.
    private struct Break {
        var end: Int
        var next: Int
        var hyphen = false
        /// A division that leaves only two letters on one side ("Ir-gendwo").
        var isShort = false
        /// How many spaces come before it in the paragraph.
        var spaces: Int
    }

    private func set(_ text: NSAttributedString, width: CGFloat, indent: CGFloat, alignment: Alignment, hyphenate: Bool, balanced: Bool) -> [Line] {
        let string = text.string as NSString, n = string.length
        let whole = CTLineCreateWithAttributedString(text)
        // Where each character begins, if it all stood in one line.
        var x = [CGFloat](repeating: 0, count: n + 1)
        CTLineEnumerateCaretOffsets(whole) { offset, index, isLeading, _ in if isLeading, index < n { x[index] = CGFloat(offset) } }
        x[n] = Self.width(whole)
        // The second half of a pair (an emoji) has no place of its own.
        for i in 1..<max(n, 1) where i < n && x[i] == 0 { x[i] = x[i - 1] }

        func isSpace(_ i: Int) -> Bool { string.character(at: i) == 0x20 }
        let space = (0..<n).first(where: isSpace).map { x[$0 + 1] - x[$0] } ?? Self.width(whole) / CGFloat(n)
        let hyphen = NSAttributedString(string: "-", attributes: text.attributes(at: 0, effectiveRange: nil))
        let hyphenWidth = Self.width(CTLineCreateWithAttributedString(hyphen))

        let breaks = breaks(in: string, x: x, hyphenation: hyphenate ? hyphenation : nil, widest: (width - indent) * 0.9)
        let last = breaks.count - 1

        /// Punctuation at the end stands a little in the margin: the edge looks straighter.
        func hang(_ b: Break) -> CGFloat {
            guard alignment == .justified, b.end > 0 else { return 0 }
            if b.hyphen { return hyphenWidth * 0.55 }
            let wide = x[b.end] - x[b.end - 1]
            switch string.character(at: b.end - 1) {
            case 0x2C, 0x2E: return wide * 0.8      // , .
            case 0x2D, 0x2013: return wide * 0.4    // - –
            default: return 0
            }
        }
        func natural(_ a: Int, _ b: Int) -> CGFloat { max(0, x[breaks[b].end] - x[breaks[a].next]) + (breaks[b].hyphen ? hyphenWidth : 0) }
        func spaces(_ a: Int, _ b: Int) -> Int { breaks[b].spaces - breaks[a].spaces - (breaks[a].next > breaks[a].end ? 1 : 0) }

        var chain: [Int]
        if alignment == .justified {
            func fit(_ a: Int, _ b: Int) -> (stretch: CGFloat, natural: CGFloat, room: CGFloat) {
                let natural = natural(a, b), room = width - (a == 0 ? indent : 0) + hang(breaks[b]), count = spaces(a, b)
                let left = room - natural
                return (count > 0 ? left / (CGFloat(count) * space) : abs(left) < 0.5 ? 0 : left > 0 ? 20 : -1, natural, room)
            }
            var best = [(cost: Double, from: Int)](repeating: (.infinity, 0), count: breaks.count)
            best[0] = (0, 0)
            for b in breaks.indices.dropFirst() {
                for a in stride(from: b - 1, through: 0, by: -1) {
                    let fit = fit(a, b)
                    if fit.natural > fit.room * 1.12 { break }
                    guard best[a].cost < .infinity, fit.stretch >= -0.34 else { continue }
                    var badness = 0.0
                    if fit.stretch < 0 { badness = pow(Double(-fit.stretch) * 3.2, 3) * 100 } else if b != last { badness = pow(Double(fit.stretch) * 1.15, 3) * 100 }
                    var cost = pow(10 + badness + (breaks[b].hyphen ? breaks[b].isShort ? 90 : 45 : 0), 2)
                    if breaks[a].hyphen, breaks[b].hyphen || b == last { cost += 6000 }
                    if b == last, a > 0, fit.natural < 12 * space { cost += 8000 }  // a lone short word
                    if best[a].cost + cost < best[b].cost { best[b] = (best[a].cost + cost, a) }
                }
            }
            chain = [last]
            while let b = chain.last, b != 0 { chain.append(best[b].cost == .infinity ? b - 1 : best[b].from) }
            chain.reverse()
            return zip(chain, chain.dropFirst()).map { a, b in
                let fit = fit(a, b), line = line(breaks[a], breaks[b], of: text)
                let isStretched = b != last || fit.stretch < 0
                let set = isStretched ? CTLineCreateJustifiedLine(line, 1, Double(fit.room)) ?? line : line
                return Line(text: set, x: a == 0 ? indent : 0, stretch: isStretched ? fit.stretch : 0, endsInHyphen: breaks[b].hyphen)
            }
        }

        // Ragged: as much as fits into each line.
        func filled(_ width: CGFloat) -> [Int] {
            var chain = [0]
            while let a = chain.last, a != last {
                var b = a + 1
                while b < last, natural(a, b + 1) <= width - (a == 0 ? indent : 0) { b += 1 }
                chain.append(b)
            }
            return chain
        }
        chain = filled(width)
        if balanced, chain.count > 2 {
            // A title over several lines: about equally long, instead of one last word alone.
            var narrow = width / CGFloat(chain.count - 1) * 0.9, wide = width
            while wide - narrow > 1 {
                let middle = (narrow + wide) / 2, tried = filled(middle)
                let fits = tried.count <= chain.count && zip(tried, tried.dropFirst()).allSatisfy { natural($0, $1) <= middle }
                if fits { wide = middle } else { narrow = middle }
            }
            chain = filled(wide)
        }
        return zip(chain, chain.dropFirst()).map { a, b in
            let line = line(breaks[a], breaks[b], of: text), room = width - Self.width(line)
            let x: CGFloat = switch alignment {
            case .centred: room / 2
            case .right: room
            default: a == 0 ? indent : 0
            }
            return Line(text: line, x: x, endsInHyphen: breaks[b].hyphen)
        }
    }

    private func line(_ from: Break, _ to: Break, of text: NSAttributedString) -> CTLine {
        let range = NSRange(location: from.next, length: max(0, to.end - from.next))
        guard to.hyphen, range.length > 0 else { return CTLineCreateWithAttributedString(text.attributedSubstring(from: range)) }
        let piece = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
        piece.append(NSAttributedString(string: "-", attributes: text.attributes(at: to.end - 1, effectiveRange: nil)))
        return CTLineCreateWithAttributedString(piece)
    }

    private func breaks(in string: NSString, x: [CGFloat], hyphenation: CFLocale?, widest: CGFloat) -> [Break] {
        let n = string.length, letters = CharacterSet.letters
        var result = [Break(end: 0, next: 0, spaces: 0)], spaces = 0, word = 0

        /// The places to divide the word at `from`.
        func hyphens(_ from: Int, _ to: Int) {
            guard let hyphenation, to - from >= 5 else { return }
            let word = string.substring(with: NSRange(location: from, length: to - from)) as CFString, length = to - from
            var places: [Int] = [], at = length
            while true {
                let place = CFStringGetHyphenationLocationBeforeIndex(word, at, CFRange(location: 0, length: length), 0, hyphenation, nil)
                guard place != kCFNotFound, place > 0, place < at else { break }
                if place >= 2, length - place >= 2 { places.append(from + place) }
                at = place
            }
            for place in places.reversed() { result.append(Break(end: place, next: place, hyphen: true, isShort: place - from < 3 || to - place < 3, spaces: spaces)) }
        }

        for i in 0..<n {
            let c = string.character(at: i)
            if c == 0x20 {
                hyphens(word, i)
                result.append(Break(end: i, next: i + 1, spaces: spaces))
                spaces += 1
                word = i + 1
            } else if Unicode.Scalar(c).map({ !letters.contains($0) }) ?? false {
                hyphens(word, i)
                word = i + 1
                // After a hyphen, a dash or a slash between two words: "Nord-Ost", an address.
                if [0x2D, 0x2013, 0x2014, 0x2F].contains(c), i > 0, i + 1 < n, string.character(at: i - 1) != 0x20, string.character(at: i + 1) != 0x20 {
                    result.append(Break(end: i + 1, next: i + 1, spaces: spaces))
                }
            }
        }
        hyphens(word, n)
        result.append(Break(end: n, next: n, spaces: spaces))

        // What's too long for a line even so (an address, a script without spaces) is divided anywhere.
        var all = [result[0]]
        for b in result.dropFirst() {
            var from = all[all.count - 1].next
            while x[b.end] - x[from] > widest {
                var to = from + 1
                while to < b.end, x[to + 1] - x[from] <= widest { to += 1 }
                let whole = string.rangeOfComposedCharacterSequence(at: to)
                if whole.location > from { to = whole.location }
                guard to < b.end else { break }
                all.append(Break(end: to, next: to, spaces: b.hyphen || b.next == b.end ? b.spaces : all[all.count - 1].spaces))
                from = to
            }
            all.append(b)
        }
        return all
    }
}
