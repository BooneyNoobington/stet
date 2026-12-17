import SwiftUI
import ZadurKit

/// What the two sides of a merge are called.
struct MergeSides {
    let here: String
    let there: String

    static func of(_ source: BookMerge.Source?) -> MergeSides {
        switch source {
        case .experiment?: MergeSides(here: BookVersions.mainVersionName, there: "Experiment")
        case .server?, nil: MergeSides(here: MergeView.device, there: "Server")
        }
    }
}

extension EnvironmentValues {
    @Entry var mergeSides = MergeSides.of(nil)
}

/// Where both sides changed the same places (this device and the server, or the main version
/// and an experiment being adopted): the writer decides, passage by passage. The Mac's
/// `ConflictSheet`, as one page to read through.
struct MergeView: View {
    @Environment(AppModel.self) private var model

    static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "Dieses iPad" : "Dieses iPhone" }

    private var source: BookMerge.Source? { model.openMerge?.merge.source }

    private var introduction: String {
        switch source {
        case .experiment(_, let name)?:
            "Die Hauptfassung und das Experiment „\(name)“ haben dieselbe Stelle unterschiedlich geändert. Entscheide, was bleiben soll. Alles andere fügt sich von selbst zusammen."
        case .server?, nil:
            "\(Self.device) und der Server haben dieselbe Stelle unterschiedlich geändert. Entscheide, was bleiben soll. Alles andere fügt sich von selbst zusammen."
        }
    }

    private var title: String {
        if case .experiment(_, let name)? = source { return "„\(name)“ übernehmen" }
        return "Zusammenführen"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text(introduction)
                        .foregroundStyle(.secondary)
                    if let open = model.openMerge {
                        ForEach(open.merge.questions) { question in
                            QuestionView(question: question, decisions: open.decisions)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
            .disabled(model.busy)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Nothing is changed yet either way; a sync asks again, an adoption is started again.
                    Button(source.map { if case .server = $0 { "Später" } else { "Abbrechen" } } ?? "Später") { model.postponeMerge() }
                        .disabled(model.busy)
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
        }
        .environment(\.mergeSides, MergeSides.of(source))
    }

    private var bottomBar: some View {
        let count = model.openMerge?.openCount ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            if model.busy || !model.status.isEmpty { StatusRow().font(.footnote) }
            HStack {
                Text(count == 0 ? "Alles entschieden" : "Noch \(count) offen").foregroundStyle(.secondary)
                Spacer()
                Button("Abschließen") { Task { await model.finishMerge() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(count > 0 || model.busy)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

/// One file: its title and everything in it to decide.
private struct QuestionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.mergeSides) private var sides
    let question: BookMerge.Question
    let decisions: MergeDecisions

    private var conflict: MergeConflict { question.conflict }
    private var noun: String {
        if conflict.sceneID != nil { return "Szene" }
        return conflict.path.hasPrefix("wiki/") ? "Wiki-Eintrag" : "Datei"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(question.title).font(.title3.weight(.semibold))
                Spacer()
                if decisions.isResolved(conflict) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Entschieden")
                }
            }
            switch conflict.kind {
            case .text(let segments):
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    switch segment {
                    case .same(let text):
                        if !ContextText.paragraphs(text).isEmpty { ContextText(text: text) }
                    case .conflict(let here, let there):
                        PassageChoice(here: here, there: there, choice: decisions.passages[conflict.path]?[index]) {
                            model.choose($0, for: conflict, passage: index)
                        }
                    }
                }
            case .deletedInMain:
                deleted(by: sides.here, editedBy: sides.there)
            case .deletedInExperiment:
                deleted(by: sides.there, editedBy: sides.here)
            case .whole:
                Text("Beide Seiten haben „\(conflict.path)“ geändert, und das lässt sich nicht absatzweise zusammenführen.")
                wholeChoices([(sides.here, .main), (sides.there, .experiment)])
            }
        }
    }

    @ViewBuilder private func deleted(by one: String, editedBy other: String) -> some View {
        Text("\(one): \(noun) gelöscht. \(other): \(noun) bearbeitet.")
        if let text = question.remaining?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            Text(text).font(.system(.body, design: .serif)).foregroundStyle(.secondary).lineLimit(8)
        }
        wholeChoices([("\(noun) behalten", .keep), ("\(noun) löschen", .delete)])
    }

    private func wholeChoices(_ options: [(String, ConflictResolution)]) -> some View {
        HStack {
            ForEach(options, id: \.0) { title, resolution in
                let chosen = decisions.wholeFile[conflict.path] == resolution
                ChoiceButton(title: title, chosen: chosen) { model.choose(resolution, forWhole: conflict) }
            }
        }
    }
}

/// A button that stays marked once it is the choice.
private struct ChoiceButton: View {
    let title: String
    let chosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if chosen { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
        .buttonStyle(.bordered)
        .tint(chosen ? .green : .accentColor)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Unchanged text around a conflict, shortened to its first and last paragraph.
private struct ContextText: View {
    let text: String

    static func paragraphs(_ text: String) -> [String] {
        SceneFile.parse(id: "", text: text).body
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        let paragraphs = Self.paragraphs(text)
        VStack(alignment: .leading, spacing: 8) {
            if paragraphs.count <= 2 {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { Text($1) }
            } else {
                Text(paragraphs.first!)
                Text(paragraphs.count == 3 ? "… ein unveränderter Absatz …" : "… \(paragraphs.count - 2) unveränderte Absätze …").italic().font(.callout)
                Text(paragraphs.last!)
            }
        }
        .font(.system(.body, design: .serif))
        .foregroundStyle(.secondary)
        .lineLimit(3)
    }
}

/// A passage in both versions, with what differs marked.
private struct PassageChoice: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.mergeSides) private var sides
    let here: String
    let there: String
    let choice: MergeDecisions.Choice?
    let choose: (MergeDecisions.Choice) -> Void
    @State private var editing = false
    /// Worked out once, not at every tap.
    @State private var marks: (here: AttributedString, there: AttributedString)?

    var body: some View {
        let layout = sizeClass == .compact ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        VStack(alignment: .leading, spacing: 12) {
            layout {
                side(sides.here, marks?.here ?? AttributedString(here), chosen: choice == .main || choice == .both) { choose(.main) }
                side(sides.there, marks?.there ?? AttributedString(there), chosen: choice == .experiment || choice == .both) { choose(.experiment) }
            }
            if case .custom(let text)? = choice {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Eigene Fassung").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(text).font(.system(.body, design: .serif))
                }
                .card(chosen: true)
            }
            HStack {
                ChoiceButton(title: "Beide behalten", chosen: choice == .both) { choose(.both) }
                ChoiceButton(title: "Selbst formulieren …", chosen: false) { editing = true }
            }
        }
        .onAppear { marks = Self.marked(here, there) }
        .sheet(isPresented: $editing) {
            OwnWording(start: start, other: other, choose: { choose(.custom($0)) })
        }
    }

    /// What "Selbst formulieren" begins with.
    private var start: String {
        switch choice {
        case .custom(let text)?: text
        case .experiment?: there.trimmingCharacters(in: .newlines)
        case .both?: here.trimmingCharacters(in: .newlines) + "\n\n" + there.trimmingCharacters(in: .newlines)
        case .main?, nil: here.trimmingCharacters(in: .newlines)
        }
    }

    /// The version it doesn't begin with, to look at meanwhile.
    private var other: (label: String, text: String)? {
        switch choice {
        case .experiment?: (sides.here, here.trimmingCharacters(in: .newlines))
        case .main?, nil: (sides.there, there.trimmingCharacters(in: .newlines))
        case .both?, .custom?: nil
        }
    }

    private func side(_ label: String, _ text: AttributedString, chosen: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text.characters.isEmpty ? AttributedString("(nichts)") : text)
                .font(.system(.body, design: .serif))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            ChoiceButton(title: chosen ? "Gewählt" : "Diese Fassung", chosen: chosen, action: action)
        }
        .card(chosen: chosen)
    }

    /// Both texts, with the words only one of them has on a coloured ground. Texts that have
    /// little in common stay plain: there, colour everywhere would only be in the way.
    static func marked(_ here: String, _ there: String) -> (here: AttributedString, there: AttributedString) {
        let here = here.trimmingCharacters(in: .newlines), there = there.trimmingCharacters(in: .newlines)
        let segments = WordDiff.diff(old: here, new: there)
        func count(_ kind: WordDiff.Segment.Kind) -> Int { segments.filter { $0.kind == kind }.reduce(0) { $0 + TextStats.words(in: $1.text) } }
        guard count(.same) * 2 > count(.inserted) + count(.removed) else { return (AttributedString(here), AttributedString(there)) }
        func text(without other: WordDiff.Segment.Kind) -> AttributedString {
            segments.filter { $0.kind != other }.reduce(into: AttributedString()) { result, segment in
                var part = AttributedString(segment.text)
                if segment.kind != .same { part.backgroundColor = .yellow.opacity(0.35) }
                result += part
            }
        }
        return (text(without: .inserted), text(without: .removed))
    }
}

/// The writer's own version of a passage.
private struct OwnWording: View {
    @Environment(\.dismiss) private var dismiss
    let start: String
    let other: (label: String, text: String)?
    let choose: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.system(.body, design: .serif))
                .lineSpacing(6)
                .scrollContentBackground(.hidden)
                .padding(.horizontal)
                .focused($focused)
                .safeAreaInset(edge: .bottom) {
                    if let other, !other.text.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(other.label).font(.caption.weight(.semibold))
                            ScrollView {
                                Text(other.text)
                                    .font(.system(.callout, design: .serif))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 120)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(.secondary)
                        .padding()
                        .background(.bar)
                    }
                }
                .navigationTitle("Eigene Fassung")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Fertig") {
                            choose(text)
                            dismiss()
                        }
                    }
                }
        }
        .interactiveDismissDisabled(text != start)
        .onAppear {
            text = start
            focused = true
        }
    }
}

private extension View {
    func card(chosen: Bool) -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chosen ? Color.green.opacity(0.7) : .clear, lineWidth: 2))
    }
}
