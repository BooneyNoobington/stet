import ZadurCore
import SwiftUI

extension BookSession {
    func loadTimeline() async -> [TimelineEntry] {
        await persist()
        return book.timeline()
    }
}

struct TimelineWindow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if let session = model.session {
                StoryTimelineView(load: { await session.loadTimeline() }, open: { id in
                    AppModel.shared.openWindowAction?(id: "main")
                    Task { await session.select(id) }
                })
                .navigationTitle("Zeitleiste – \(session.manifest.title)")
            } else {
                ContentUnavailableView("Kein Buch geöffnet", systemImage: "calendar",
                                       description: Text("Die Zeitleiste gehört zu einem Buch. Öffne zuerst ein Buch."))
            }
        }
        .frame(minWidth: 640, minHeight: 480)
    }
}
