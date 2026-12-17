import ZadurCore
import SwiftUI

extension BookSession {
    func loadStats() async {
        stats = try? await book.writingStats()
    }

    /// Words saved in versions today, plus what's written since the last version.
    var wordsToday: Int { (stats ?? .empty).wordsToday(lastVersion: lastVersion, totalWords: totalWords) }
}

// MARK: - The statistics window

struct StatsWindow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if let session = model.session {
                StatsView(session: session)
            } else {
                ContentUnavailableView("Kein Buch geöffnet", systemImage: "chart.bar",
                                       description: Text("Die Statistik gehört zu einem Buch. Öffne zuerst ein Buch."))
            }
        }
        .frame(minWidth: 640, minHeight: 520)
    }
}

/// The open book's statistics (`WritingStatsView`), kept current while the writer types.
struct StatsView: View {
    @ObservedObject var session: BookSession

    var body: some View {
        WritingStatsView(
            stats: session.stats,
            book: WritingStatsBook(
                manifest: session.manifest, totalWords: session.totalWords, wordCounts: session.wordCounts,
                doneScenes: Set(session.statuses.filter { $0.value == .done }.keys),
                lastVersion: session.lastVersion, unsavedMinutes: session.unsavedMinutes
            ),
            device: "Mac",
            setGoal: { goal in session.updateBook { $0.goal = goal } }
        )
        .navigationTitle("Statistik – \(session.manifest.title)")
        .task { await session.loadStats() }
    }
}
