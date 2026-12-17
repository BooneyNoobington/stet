import Foundation

extension Book {
    /// Statistics of the whole history (`BookVersions.writingStats`, with the git program).
    public func writingStats(calendar: Calendar = .current) async throws -> WritingStats {
        try await versions.writingStats(wordCountsFile: WritingStats.wordCountsFile(inBook: url), calendar: calendar)
    }

    func loadWordCounts() -> [String: Int] { WritingStats.loadWordCounts(WritingStats.wordCountsFile(inBook: url)) }

    /// Every placed scene in reading order, with its story time (`Manifest.timeline`).
    public func timeline() -> [TimelineEntry] {
        manifest.timeline { try? readScene($0) }
    }
}
