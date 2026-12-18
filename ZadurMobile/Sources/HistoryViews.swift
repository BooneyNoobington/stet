import SwiftUI
import ZadurKit

/// "Verlauf": the open scene's versions and snapshots (as the Mac's inspector lists them), then
/// the book's versions and the timings.
struct VersionsSheet: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if let history = model.sceneHistory {
                    Section {
                        ForEach(history.versions) { version in
                            NavigationLink {
                                SceneVersionView(version: version, current: history.current, close: close)
                            } label: {
                                SceneVersionRow(version: version)
                            }
                        }
                    } header: {
                        Text("„\(history.title)“")
                    } footer: {
                        Text("Schnappschüsse sichert Zadur von selbst: wenn du die App verlässt, das Buch schließt und alle zehn Minuten. Tippe auf einen Eintrag, um ihn mit dem jetzigen Text zu vergleichen.")
                    }
                }
                Section("Versionen des Buchs") {
                    ForEach(model.versions) { version in
                        NavigationLink {
                            VersionProofView(version: version)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(version.subject)
                                HStack {
                                    Text("\(version.author) · \(version.date.formatted(date: .abbreviated, time: .shortened)) · \(version.shortHash)")
                                        .font(.caption).foregroundStyle(.secondary)
                                    ProofBadges(commit: version.hash)
                                }
                                if let milestone = model.milestone(at: version.hash) { MilestoneLabel(milestone: milestone) }
                            }
                        }
                    }
                }
                LogSection()
            }
            .navigationTitle("Verlauf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fertig", action: close) }
            .task { await model.loadSceneHistory() }
        }
    }
}

private struct SceneVersionRow: View {
    @Environment(AppModel.self) private var model
    let version: MobileBook.VersionText

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(version.commit.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.callout.weight(.medium))
                if !version.isSnapshot { ProofBadges(commit: version.commit.hash) }
                Spacer()
                Text(words(TextStats.words(in: version.text)))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if version.isSnapshot {
                Text("Schnappschuss")
                    .font(.caption2)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            } else {
                Text(version.commit.subject)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
                if let milestone = model.milestone(at: version.commit.hash) { MilestoneLabel(milestone: milestone) }
            }
        }
    }
}

/// A milestone at a version, as the Mac's history shows it: the writer's with a flag, an
/// export's plainer.
struct MilestoneLabel: View {
    let milestone: Milestone

    var body: some View {
        if milestone.isExport {
            Label(milestone.name, systemImage: "square.and.arrow.up").font(.caption).foregroundStyle(.secondary)
        } else {
            Label(milestone.name, systemImage: "flag.fill").font(.caption.weight(.medium)).foregroundStyle(.purple)
        }
    }
}

private func words(_ count: Int) -> String { count == 1 ? "1 Wort" : "\(count) Wörter" }

/// An older text of the scene, compared with the text now: what has come since is green, what
/// has gone is struck through (as on the Mac).
struct SceneVersionView: View {
    @Environment(AppModel.self) private var model
    let version: MobileBook.VersionText
    let current: String
    let close: () -> Void
    @State private var restoring = false

    private var segments: [WordDiff.Segment] { WordDiff.diff(old: version.text, new: current) }

    var body: some View {
        let segments = segments
        let summary = WordDiff.summary(of: segments)
        let same = version.text == current
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(same ? "Gleich wie der Text jetzt."
                     : "Seitdem: \(words(summary.insertedWords)) dazu, \(words(summary.removedWords)) weg.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(attributed(segments))
                    .font(.system(.body, design: .serif))
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(version.isSnapshot ? "Schnappschuss" : "Fassung")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                Button {
                    restoring = true
                    Task {
                        if await model.restore(version) { close() }
                        restoring = false
                    }
                } label: {
                    Text("Diese Fassung wiederherstellen").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(same || restoring || model.busy)
                Text("Vom \(version.commit.date.formatted(date: .long, time: .shortened)). Der Text jetzt bleibt im Verlauf.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .background(.bar)
        }
    }

    private func attributed(_ segments: [WordDiff.Segment]) -> AttributedString {
        var result = AttributedString()
        for segment in segments {
            var piece = AttributedString(segment.text)
            switch segment.kind {
            case .same: break
            case .inserted: piece.backgroundColor = .green.opacity(0.22)
            case .removed:
                piece.foregroundColor = .red.opacity(0.85)
                piece.strikethroughStyle = .single
            }
            result += piece
        }
        return result
    }
}
