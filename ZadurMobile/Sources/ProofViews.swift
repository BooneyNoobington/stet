import SwiftUI
import UniformTypeIdentifiers
import ZadurKit

// MARK: - Settings (the Mac's "Signatur & Zeitstempel")

struct ProofSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var newName = ""
    @State private var newURL = ""
    @State private var testLines: [String] = []
    @State private var isTesting = false

    private var canAdd: Bool { !newName.trimmingCharacters(in: .whitespaces).isEmpty && newURL.trimmingCharacters(in: .whitespaces).hasPrefix("https://") }

    var body: some View {
        @Bindable var proofs = model.proofs
        Form {
            Section {
                Toggle("Versionen signieren", isOn: Binding(get: { proofs.signs }, set: { on in Task { await model.setSigns(on) } }))
                if let key = proofs.publicKey {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Schlüssel dieses \(AppModel.deviceName)s")
                        Text(key.fingerprint)
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .contextMenu {
                        Button("Öffentlichen Schlüssel kopieren", systemImage: "doc.on.doc") { UIPasteboard.general.string = key.line }
                    }
                } else if let problem = proofs.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            } header: {
                Text("Signatur")
            } footer: {
                Text("Mit einer Signatur unterschreibt Zadur jede gesicherte Version und jeden Meilenstein. So lässt sich zeigen, dass ein Stand von dir stammt und seitdem nicht verändert wurde. Schnappschüsse bleiben unsigniert. Der Schlüssel entsteht auf diesem \(AppModel.deviceName) und bleibt hier; sein öffentlicher Teil reist mit dem Buch, damit deine anderen Geräte die Signatur erkennen.")
            }

            Section {
                Toggle("Zeitstempel holen", isOn: $proofs.timestampsOn)
            } header: {
                Text("Zeitstempel")
            } footer: {
                Text("Täglich bei der ersten gesicherten Version und bei jedem Meilenstein. Ohne Internet holt Zadur sie später nach.")
            }

            Section {
                ForEach(proofs.authorities) { authority in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(authority.name)
                        Text(authority.url).font(.caption).foregroundStyle(.secondary)
                    }
                    .deleteDisabled(proofs.authorities.count < 2)
                }
                .onDelete { proofs.authorities.remove(atOffsets: $0) }
                if proofs.authorities != TimestampAuthority.defaults {
                    Button("Voreinstellung") { proofs.authorities = TimestampAuthority.defaults }
                }
                Button {
                    isTesting = true
                    Task {
                        testLines = await proofs.testAuthorities()
                        isTesting = false
                    }
                } label: {
                    HStack {
                        Text("Dienste testen")
                        if isTesting { Spacer(); ProgressView() }
                    }
                }
                .disabled(isTesting)
                ForEach(testLines, id: \.self) { Text($0).font(.caption) }
            } header: {
                Text("Dienste")
            } footer: {
                Text("Ein Zeitstempeldienst bestätigt mit seiner Unterschrift, dass es einen Stand zu einem Zeitpunkt gab. Zadur schickt dafür nur eine Prüfsumme (SHA-256); aus ihr lässt sich der Text nicht zurückgewinnen. Die Dienste erfahren aber deine IP-Adresse und wann du stempelst. Der Test schickt eine zufällige Prüfsumme, nichts aus einem Buch.")
            }

            Section {
                TextField("Name des Dienstes", text: $newName)
                TextField("https://…", text: $newURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Hinzufügen") {
                    let url = newURL.trimmingCharacters(in: .whitespaces)
                    if !proofs.authorities.contains(where: { $0.url == url }) {
                        proofs.authorities.append(TimestampAuthority(name: newName.trimmingCharacters(in: .whitespaces), url: url))
                    }
                    newName = ""
                    newURL = ""
                }
                .disabled(!canAdd)
            } header: {
                Text("Eigener Dienst")
            } footer: {
                Text("Nur mit https://. Zum Entfernen einen Dienst nach links wischen.")
            }
        }
        .navigationTitle("Signatur & Zeitstempel")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - In the Verlauf

/// The small signs at a version: signature and timestamp, as on the Mac.
struct ProofBadges: View {
    @Environment(AppModel.self) private var model
    let commit: String

    var body: some View {
        HStack(spacing: 4) {
            if let info = model.signatures[commit], info.isSigned {
                Image(systemName: info.state.symbol)
                    .foregroundStyle(info.state.color)
                    .accessibilityLabel(info.text(labels: model.signerLabels))
            }
            if !(model.stamps[commit] ?? []).isEmpty {
                Image(systemName: "clock.badge.checkmark")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Mit Zeitstempel")
            }
        }
        .font(.caption)
    }
}

/// One version: what's in it, who signed it, when it was stamped, and its proof.
struct VersionProofView: View {
    @Environment(AppModel.self) private var model
    let version: GitCommit

    var body: some View {
        List {
            Section {
                Text(version.subject)
                LabeledContent("Gesichert", value: version.date.formatted(date: .long, time: .shortened))
                LabeledContent("Von", value: version.author)
                LabeledContent("Kennung") { Text(version.shortHash).monospaced() }
                if let milestone = model.milestone(at: version.hash) { MilestoneLabel(milestone: milestone) }
            }
            ProofSections(commit: version.hash)
        }
        .navigationTitle("Version")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadSignatures(for: [version.hash]) }
    }
}

/// A version's signature and stamps, and "Nachweis sichern".
private struct ProofSections: View {
    @Environment(AppModel.self) private var model
    let commit: String

    var body: some View {
        let info = model.signatures[commit] ?? .unsigned
        let stamps = model.stamps[commit] ?? []
        Section("Signatur") {
            if info.isSigned {
                Label {
                    Text(info.text(labels: model.signerLabels))
                } icon: {
                    Image(systemName: info.state.symbol).foregroundStyle(info.state.color)
                }
            } else {
                Text("Nicht signiert").foregroundStyle(.secondary)
            }
        }
        Section("Zeitstempel") {
            if stamps.isEmpty { Text("Noch keiner").foregroundStyle(.secondary) }
            ForEach(stamps) { stamp in
                VStack(alignment: .leading, spacing: 1) {
                    Text(stamp.authority + (stamp.fileName.map { " – \($0)" } ?? ""))
                    Text(stamp.time.formatted(date: .long, time: .standard)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        SaveProofSection(title: "Nachweis sichern …") { try await model.makeProof(for: commit) }
    }
}

/// Makes a proof folder and asks in which place (Files) it should go.
private struct SaveProofSection: View {
    let title: String
    let make: () async throws -> URL
    @State private var folder: URL?
    @State private var asksWhere = false
    @State private var isMaking = false
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                isMaking = true
                message = nil
                Task {
                    do {
                        folder = try await make()
                        asksWhere = true
                    } catch {
                        message = "Der Nachweis konnte nicht angelegt werden: \(error.localizedDescription)"
                    }
                    isMaking = false
                }
            } label: {
                HStack {
                    Text(title)
                    if isMaking { Spacer(); ProgressView() }
                }
            }
            .disabled(isMaking)
            .fileMover(isPresented: $asksWhere, file: folder) { result in
                switch result {
                case .success: message = "Gesichert. In „LIESMICH.txt“ steht, wie man den Nachweis prüft."
                case .failure(let error): message = error.localizedDescription
                }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text("Ein Ordner mit dem Text, den Zeitstempeln, der Signatur und einer Anleitung, mit der jeder den Nachweis ohne Zadur prüfen kann.")
        }
    }
}

// MARK: - The book's proofs (the Mac's "Nachweise" in the inspector)

struct ProofSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choosesFile = false
    @State private var checked: (file: URL, text: String, isStamped: Bool)?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Dieses Buch") { Text(model.proofSummary).multilineTextAlignment(.trailing) }
                    if let last = model.lastStamp {
                        LabeledContent("Letzter Zeitstempel") {
                            Text("\(last.authority), \(last.time.formatted(date: .abbreviated, time: .shortened))").multilineTextAlignment(.trailing)
                        }
                    }
                    if model.pendingStamps > 0, let problem = model.stampProblem {
                        Text(problem).font(.footnote).foregroundStyle(.orange)
                    }
                    Button {
                        Task { await model.stampNow() }
                    } label: {
                        HStack {
                            Text("Zeitstempel jetzt holen")
                            if model.isStamping { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!model.proofs.timestampsOn || model.isStamping || model.busy)
                    NavigationLink("Signatur & Zeitstempel einrichten") { ProofSettingsView() }
                } footer: {
                    Text(model.hasServer && !model.syncsByItself ? "Neue Zeitstempel reisen mit dem nächsten Abgleichen zu deinen anderen Geräten." : "")
                }
                if let last = model.versions.first {
                    Section("Letzte Version") {
                        NavigationLink {
                            VersionProofView(version: last)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(last.subject)
                                HStack {
                                    Text(last.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                    ProofBadges(commit: last.hash)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button("Datei prüfen …") { choosesFile = true }
                    if let checked { Text(checked.text).font(.callout).textSelection(.enabled) }
                    if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
                } header: {
                    Text("Exportierte Dateien")
                } footer: {
                    Text("Ob eine Datei, etwa ein PDF für einen Verlag, aus diesem Buch stammt und seitdem unverändert ist: Zadur vergleicht ihre Prüfsumme mit den Zeitstempeln.")
                }
                if let checked, checked.isStamped {
                    SaveProofSection(title: "Nachweis für „\(checked.file.lastPathComponent)“ sichern …") {
                        try await model.makeProof(forFile: checked.file)
                    }
                }
            }
            .navigationTitle("Nachweise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.item]) { result in
                Task { await check(result) }
            }
        }
    }

    /// iOS lends the file only for a moment: a copy is checked, and goes into its proof.
    private func check(_ result: Result<URL, Error>) async {
        checked = nil
        problem = nil
        do {
            let file = try result.get()
            let lent = file.startAccessingSecurityScopedResource()
            defer { if lent { file.stopAccessingSecurityScopedResource() } }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pruefen-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.copyItem(at: file, to: copy)
            let found = try await model.check(file: copy)
            checked = (copy, found.text, !found.stamps.isEmpty)
        } catch {
            problem = error.localizedDescription
        }
    }
}
