import SwiftUI
import ZadurKit

/// "Sichern unter …": a whole copy of the open book under another name, to go on writing in.
struct SaveCopySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var keepsServer = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name der Kopie", text: $name)
                        .submitLabel(.done)
                        .onSubmit(save)
                } footer: {
                    Text("Eine vollständige Kopie mit allen Versionen. Danach schreibst du in der Kopie weiter; das Original bleibt, wie es jetzt ist. Unter diesem Namen steht sie bei deinen Büchern, der Titel des Buchs bleibt.")
                }
                if model.hasServer {
                    Section {
                        Toggle("Mit dem Server verbunden bleiben", isOn: $keepsServer)
                    } footer: {
                        Text(BookCopy.serverExplanation)
                    }
                }
            }
            .navigationTitle("Sichern unter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Sichern", action: save).disabled(isEmpty) }
            }
            .onAppear { name = model.suggestedCopyName }
        }
    }

    private var isEmpty: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func save() {
        guard !isEmpty else { return }
        dismiss()
        Task { await model.saveCopy(named: name, keepServer: keepsServer) }
    }
}

/// The open book's backups, and how backups are made on this device.
struct BackupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choosesFolder = false
    /// Keeps the folder readable while its files can be shared from here.
    @State private var access: BackupFolder.Access?

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Button { Task { await model.backUp() } } label: {
                        HStack {
                            Label("Jetzt sichern", systemImage: "archivebox")
                            Spacer()
                            if model.isBackingUp { ProgressView() }
                        }
                    }
                    .disabled(model.isBackingUp)
                    if let problem = model.backupProblem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } footer: {
                    Text(Backup.explanation)
                }

                Section {
                    Toggle("Einmal am Tag von selbst", isOn: $model.backupSettings.automatic)
                    Stepper("Die letzten \(model.backupSettings.keep) behalten", value: $model.backupSettings.keep, in: 1...100)
                } footer: {
                    Text("Beim Öffnen eines Buchs und nach „Version sichern“, für alle Bücher auf diesem \(AppModel.deviceName).")
                }

                Section {
                    LabeledContent("Ordner", value: folderName)
                    Button("Anderen Ordner wählen …") { choosesFolder = true }
                    if model.backupSettings.folder.bookmark != nil {
                        Button("Wieder in Zadurs eigenem Ordner") { model.backupSettings.folder = BackupFolder() }
                    }
                } footer: {
                    Text("Ein Backup nur auf diesem \(AppModel.deviceName) geht mit ihm verloren. Sicherer ist ein Ordner in iCloud Drive, Nextcloud oder auf einem USB-Stick.")
                }

                Section("Vorhanden") {
                    if model.backups.isEmpty {
                        Text("Noch keine Backups dieses Buchs in diesem Ordner.").foregroundStyle(.secondary)
                    }
                    ForEach(model.backups) { backup in
                        ShareLink(item: backup.url) {
                            HStack {
                                Text(backup.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Color.primary)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(backup.size), countStyle: .file)).foregroundStyle(Color.secondary)
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        .accessibilityHint("Teilen oder in Dateien sichern")
                    }
                }
            }
            .navigationTitle("Backups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
            .fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { result in
                do {
                    model.backupSettings.folder = try BackupFolder(chosen: try result.get())
                } catch {
                    model.backupProblem = error.localizedDescription
                }
            }
            .onChange(of: model.backupSettings.folder, initial: true) {
                access = try? model.backupSettings.folder.open()
                model.backupProblem = nil
                model.listBackups()
            }
        }
    }

    private var folderName: String {
        guard model.backupSettings.folder.bookmark != nil else { return "Zadur › Backups" }
        return access?.url.lastPathComponent ?? "Nicht erreichbar"
    }
}

/// In the library's settings: a backup becomes a book on the shelf.
struct RestoreSection: View {
    @Environment(AppModel.self) private var model
    /// Closes the settings, once a file is chosen.
    let close: () -> Void
    @State private var choosesFile = false
    /// The backup folder, where the file chooser starts.
    @State private var access: BackupFolder.Access?

    var body: some View {
        Section {
            Button("Backup wiederherstellen …") {
                access = try? model.backupSettings.folder.open()
                choosesFile = true
            }
                .fileDialogDefaultDirectory(access?.url)
                .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.zip]) { result in
                    switch result {
                    case .success(let zip):
                        close()
                        Task { await model.restoreBackup(zip) }
                    case .failure(let error):
                        model.say(error.localizedDescription, problem: true)
                    }
                }
        } header: {
            Text("Backups")
        } footer: {
            Text("Aus einer Backup-Datei (.crea.zip) vom \(AppModel.deviceName) oder vom Mac. Ein vorhandenes Buch gleichen Namens bleibt unangetastet. Backups anlegen: im Buch auf den Titel tippen.")
        }
    }
}
