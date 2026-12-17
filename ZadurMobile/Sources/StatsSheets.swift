import SwiftUI
import ZadurKit

/// "Statistik": the open book's statistics, as the Mac shows them (`WritingStatsView`).
struct StatsSheet: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if let book = model.statsBook {
                    WritingStatsView(stats: model.stats, book: book, device: AppModel.deviceName) { model.setBookGoal($0) }
                }
            }
            .navigationTitle("Statistik")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig", action: close) } }
            .task { await model.loadStats() }
        }
    }
}

/// "Zeitleiste": the scenes in story order, as the Mac shows them (`StoryTimelineView`).
/// Tapping a scene opens it.
struct TimelineSheet: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    var body: some View {
        NavigationStack {
            StoryTimelineView(load: { await model.timeline() }, open: { id in
                model.selectedSceneID = id
                close()
            })
            .navigationTitle("Zeitleiste")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fertig", action: close) } }
        }
    }
}
