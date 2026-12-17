import Foundation

/// Writing statistics from the history. Every saved version records the book's words
/// (`Crea-Words`), the change (`Crea-Words-Delta`) and the active minutes
/// (`Crea-Active-Minutes`; Stet 1.0 wrote them with `Stet-`); for versions from before Zadur the
/// words are counted once from the files of that time and remembered on the device
/// (`wordCountsFile`). Both apps read them with `BookVersions.writingStats`.
public struct WritingStats: Equatable {
    public struct Point: Equatable, Identifiable {
        public let commit: String
        public let date: Date
        public let words: Int
        public var id: String { commit }
    }

    public struct Day: Equatable, Identifiable {
        /// Start of the day (local calendar).
        public let day: Date
        /// Net change in words (written minus deleted).
        public var words: Int
        public var minutes: Int
        public var versions: Int
        public var id: Date { day }
    }

    /// Words in the book over time, along the open version's history, oldest first.
    public var progress: [Point]
    /// Writing per day, from all versions on all branches (experiments too), oldest first.
    public var days: [Day]

    public init(progress: [Point], days: [Day]) {
        self.progress = progress
        self.days = days
    }

    public func day(_ date: Date, calendar: Calendar = .current) -> Day? {
        let start = calendar.startOfDay(for: date)
        return days.first { $0.day == start }
    }

    /// Net words and minutes from `start` (inclusive) to `end` (exclusive).
    public func total(from start: Date, to end: Date) -> (words: Int, minutes: Int, days: Int) {
        let range = days.filter { $0.day >= start && $0.day < end }
        return (range.reduce(0) { $0 + $1.words }, range.reduce(0) { $0 + $1.minutes }, range.count)
    }

    /// Days in a row with writing (a version with words added, or 5 active minutes), up to today.
    /// Today doesn't break the streak while it's still empty.
    public func streak(until today: Date = Date(), calendar: Calendar = .current) -> Int {
        let wrote = Set(days.filter { $0.words > 0 || $0.minutes >= 5 }.map(\.day))
        var day = calendar.startOfDay(for: today)
        if !wrote.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while wrote.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    /// Per day, from versions (oldest first) with their net change and minutes.
    static func days(from versions: [(date: Date, delta: Int, minutes: Int)], calendar: Calendar) -> [Day] {
        var byDay: [Date: Day] = [:]
        for version in versions {
            let start = calendar.startOfDay(for: version.date)
            var day = byDay[start] ?? Day(day: start, words: 0, minutes: 0, versions: 0)
            day.words += version.delta
            day.minutes += version.minutes
            day.versions += 1
            byDay[start] = day
        }
        return byDay.values.sorted { $0.day < $1.day }
    }

    public static let empty = WritingStats(progress: [], days: [])

    /// Words written today: those in today's versions, plus what's written since the last one.
    /// The last version's words come from its trailer, or (made without one) from its files, as
    /// `progress` counted them.
    public func wordsToday(lastVersion: GitCommit?, totalWords: Int, now: Date = Date(), calendar: Calendar = .current) -> Int {
        let saved = day(now, calendar: calendar)?.words ?? 0
        let lastSaved = lastVersion.flatMap { version in
            version.trailers["Words"].flatMap(Int.init) ?? progress.last { $0.commit == version.hash }?.words
        } ?? totalWords
        return saved + (totalWords - lastSaved)
    }

    /// Where a book remembers the words of versions from before Zadur (`.local`, not in git).
    public static func wordCountsFile(inBook url: URL) -> URL {
        url.appendingPathComponent(".local").appendingPathComponent("zadur-word-counts.json")
    }

    package static func loadWordCounts(_ file: URL?) -> [String: Int] {
        guard let file, let data = try? Data(contentsOf: file),
              let counts = try? JSONDecoder().decode([String: Int].self, from: data)
        else { return [:] }
        return counts
    }

    static func saveWordCounts(_ counts: [String: Int], to file: URL?) {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(counts) { try? data.write(to: file, options: .atomic) }
    }
}

extension BookVersions {
    /// Statistics of the whole history: every version on every branch (experiments too) for the
    /// days, the first-parent line of `HEAD` for how the book grew. Versions without word counts
    /// (from before Zadur) are counted from their files once, then remembered in `wordCountsFile`.
    public func writingStats(wordCountsFile: URL?, calendar: Calendar = .current) async throws -> WritingStats {
        let branches = await engine.references(under: "refs/heads/")
        let commits = try await engine.log(from: branches + ["HEAD"], hiding: nil, path: nil, followRenames: false, limit: nil)
        guard !commits.isEmpty else { return .empty }
        var cache = WritingStats.loadWordCounts(wordCountsFile)
        let cacheSize = cache.count

        var byHash: [String: GitCommit] = [:]
        for commit in commits { byHash[commit.hash] = commit }

        func counted(_ hash: String) async -> Int {
            if let cached = cache[hash] { return cached }
            let words = (try? await wordsInTree(hash)) ?? 0
            cache[hash] = words
            return words
        }
        func words(of commit: GitCommit) async -> Int {
            if let value = commit.trailers["Words"].flatMap(Int.init) { return value }
            return await counted(commit.hash)
        }

        var versions: [(date: Date, delta: Int, minutes: Int)] = []
        for commit in commits where commit.parents.count <= 1 {
            let minutes = commit.trailers["Active-Minutes"].flatMap(Int.init) ?? 0
            var delta: Int
            if let value = commit.trailers["Words-Delta"].flatMap(Int.init) {
                delta = value
            } else {
                var before = 0
                if let parent = commit.parents.first {
                    before = if let known = byHash[parent] { await words(of: known) } else { await counted(parent) }
                }
                delta = await words(of: commit) - before
            }
            versions.append((commit.date, delta, minutes))
        }

        // The open version's line (`git rev-list --first-parent HEAD`), in history order: dates
        // can tie, or be off on another device's clock.
        var line: [GitCommit] = []
        var next = await engine.resolve("HEAD")
        var seen = Set<String>()
        while let hash = next, seen.insert(hash).inserted, let commit = byHash[hash] {
            line.append(commit)
            next = commit.parents.first
        }
        var progress: [WritingStats.Point] = []
        for commit in line.reversed() {
            progress.append(.init(commit: commit.hash, date: commit.date, words: await words(of: commit)))
        }

        if cache.count != cacheSize { WritingStats.saveWordCounts(cache, to: wordCountsFile) }
        return WritingStats(
            // By date; versions with the same time keep their history order.
            progress: progress.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }.map(\.element),
            days: WritingStats.days(from: versions.sorted { $0.date < $1.date }, calendar: calendar)
        )
    }

    /// Words in a version's scenes: `scenes/` in a Zadur book; otherwise (before the import) the
    /// folder with the most Markdown files, e.g. "Szenen/".
    func wordsInTree(_ revision: String) async throws -> Int {
        let files = try await engine.files(at: revision).filter { $0.key.lowercased().hasSuffix(".md") }
        func directory(of path: String) -> String { (path as NSString).deletingLastPathComponent }
        let folder: String
        if files.keys.contains(where: { $0.hasPrefix(SceneFile.folder + "/") }) {
            folder = SceneFile.folder
        } else {
            // The top folder usually holds notes and read-mes; it counts only if there is nothing else.
            let counts = Dictionary(grouping: files.keys, by: directory(of:)).mapValues(\.count)
                .filter { !$0.key.hasPrefix(WikiEntry.folder) && !$0.key.hasPrefix(VersionMessage.feedbackFolder) }
            let folders = counts.count > 1 ? counts.filter { !$0.key.isEmpty } : counts
            folder = folders.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
        }
        let scenes = files.filter { directory(of: $0.key) == folder }
        let blobs = try await engine.blobs(Array(Set(scenes.values)))
        return scenes.values.reduce(0) { total, id in
            let text = String(decoding: blobs[id] ?? Data(), as: UTF8.self)
            return total + TextStats.words(in: SceneFile.parse(id: "", text: text).body)
        }
    }
}

extension Manifest {
    /// The book's word goal, if the writer set one.
    public var goal: Int? {
        get { wordGoal }
        set { wordGoal = newValue.flatMap { $0 > 0 ? $0 : nil } }
    }
}
