import Foundation
import Security

// MARK: - Proof package ("Nachweis")

/// A folder anyone can check without Zadur: the text, the receipt, the stamps, the signature,
/// and a read-me in plain German with the commands to check each of them.
public enum Proof {
    /// The book a proof is from.
    public struct Source {
        public let title: String
        public let authors: [String]
        public let stamps: BookStamps

        public init(title: String, authors: [String], stamps: BookStamps) {
            self.title = title
            self.authors = authors
            self.stamps = stamps
        }
    }

    /// Signs the proof's main file with the writer's key.
    public struct Signer {
        public let label: String
        public let sign: (URL) async throws -> DetachedSignature

        public init(label: String, sign: @escaping (URL) async throws -> DetachedSignature) {
            self.label = label
            self.sign = sign
        }
    }

    /// For a version: its files in `Buch/`, the receipt, its stamps.
    public static func writeVersion(
        _ commit: String,
        of book: Source,
        stamps: [StampRecord],
        signing: Signer?,
        versionSignature: SignatureInfo?,
        to folder: URL,
        anchors: [SecCertificate]? = nil
    ) async throws -> URL {
        let fm = FileManager.default
        // Versions Stet 1.0 stamped have receipts with its header: use the one the stamps are for.
        let versionStamps = stamps.filter { $0.kind == .version }
        var receipt = try await book.stamps.receipt(for: commit)
        if !versionStamps.contains(where: { $0.digest == receipt.digest }) {
            let legacy = try await book.stamps.receipt(for: commit, header: Receipt.legacyHeader)
            if versionStamps.contains(where: { $0.digest == legacy.digest }) { receipt = legacy }
        }
        let stamps = versionStamps.filter { $0.digest == receipt.digest }
        try fm.createDirectory(at: folder.appendingPathComponent("Buch"), withIntermediateDirectories: true)
        try await book.stamps.writeFiles(of: receipt.commit, to: folder.appendingPathComponent("Buch"))
        try receipt.data.write(to: folder.appendingPathComponent("Beleg.txt"))

        let date = (try? await book.stamps.engine.log(from: receipt.commit, limit: 1))?.first?.date
        let stampLines = try writeStamps(stamps, to: folder, anchors: anchors)
        let signature = await sign(folder.appendingPathComponent("Beleg.txt"), with: signing, into: folder)

        var text = heading("Nachweis für „\(book.title)“", "=")
        if !book.authors.isEmpty { text += "von \(book.authors.joined(separator: ", "))\n" }
        text += "Version vom \(date.map(long) ?? "?") · erstellt mit Zadur am \(long(Date()))\n\n"
        text += heading("Was dieser Nachweis belegt", "-")
        text += """
        Der Ordner „Buch“ enthält alle Dateien des Buchs in genau dieser Version: den Text aller
        Szenen (Ordner „scenes“), den Aufbau (manuscript.yaml) und alles Weitere. Die Datei
        „Beleg.txt“ listet jede dieser Dateien mit ihrer SHA-256-Prüfsumme auf, einem digitalen
        Fingerabdruck: Ändert sich auch nur ein Zeichen, ändert sich die Prüfsumme.


        """
        text += stampParagraph(stampLines, what: "diesen Beleg")
        if signature != nil, let signing {
            text += "Außerdem ist „Beleg.txt“ signiert (\(signing.label)). Die Signatur zeigt, dass der Nachweis\nvon der Person stammt, die diesen Schlüssel besitzt.\n\n"
        }
        text += heading("So prüfen Sie den Nachweis", "-")
        text += howTo
        text += """
        1. Die Dateien passen zum Beleg:
             cd Buch && shasum -a 256 -c ../Beleg.txt; cd ..
           Jede Datei muss mit „OK“ gemeldet werden. Die Warnung über „improperly formatted“
           Zeilen betrifft nur die drei Kopfzeilen des Belegs und ist normal.


        """
        text += checkSteps(stampLines, data: "Beleg.txt", first: 2)
        if let signature { text += "\(stampLines.isEmpty ? 2 : 3). " + signature.instructions + "\n\n" }
        text += heading("Technische Angaben", "-")
        text += "Version (git-Commit): \(receipt.commit)\nSHA-256 von Beleg.txt: \(receipt.digest.hex)\n"
        if let versionSignature, versionSignature.isSigned {
            text += "Im Verlauf des Buchs ist diese Version selbst signiert (\(describe(versionSignature)), Schlüssel \(versionSignature.key)).\n"
        }
        text += technicalStamps(stampLines)
        try Data(text.utf8).write(to: folder.appendingPathComponent("LIESMICH.txt"))
        return folder
    }

    /// For an exported file: the file itself and its stamps.
    public static func writeFile(
        _ file: URL,
        of book: Source,
        stamps: [StampRecord],
        signing: Signer?,
        to folder: URL,
        anchors: [SecCertificate]? = nil
    ) async throws -> URL {
        let fm = FileManager.default
        let digest = try Data(contentsOf: file).sha256
        let stamps = stamps.filter { $0.digest == digest }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(file.lastPathComponent)
        if fm.fileExists(atPath: copy.path) { try fm.removeItem(at: copy) }
        try fm.copyItem(at: file, to: copy)
        let stampLines = try writeStamps(stamps, to: folder, anchors: anchors)
        let signature = await sign(copy, with: signing, into: folder)
        let name = file.lastPathComponent

        var text = heading("Nachweis für „\(name)“", "=")
        text += "aus dem Buch „\(book.title)“"
        if !book.authors.isEmpty { text += " von \(book.authors.joined(separator: ", "))" }
        text += " · erstellt mit Zadur am \(long(Date()))\n\n"
        text += heading("Was dieser Nachweis belegt", "-")
        text += "Die Datei „\(name)“ hat die SHA-256-Prüfsumme\n  \(digest.hex)\n– einen digitalen Fingerabdruck: Ändert sich auch nur ein Zeichen, ändert sich die Prüfsumme.\n\n"
        text += stampParagraph(stampLines, what: "genau diese Datei")
        if signature != nil, let signing {
            text += "Außerdem ist die Datei signiert (\(signing.label)). Die Signatur zeigt, dass sie von der\nPerson stammt, die diesen Schlüssel besitzt.\n\n"
        }
        text += heading("So prüfen Sie den Nachweis", "-")
        text += howTo
        text += "1. Die Prüfsumme der Datei:\n     shasum -a 256 \"\(name)\"\n   Es muss \(digest.hex) erscheinen.\n\n"
        text += checkSteps(stampLines, data: name, first: 2)
        if let signature { text += "\(stampLines.isEmpty ? 2 : 3). " + signature.instructions + "\n\n" }
        text += heading("Technische Angaben", "-")
        text += "SHA-256 der Datei: \(digest.hex)\n"
        if let commit = stamps.first?.commit { text += "Exportiert aus Version (git-Commit): \(commit)\n" }
        text += technicalStamps(stampLines)
        try Data(text.utf8).write(to: folder.appendingPathComponent("LIESMICH.txt"))
        return folder
    }

    // MARK: Pieces

    struct StampFile {
        let record: StampRecord
        let file: String
        let certificates: String
        let verification: TimestampVerification?
        let rootName: String?
        let rootFingerprint: String?
    }

    /// A service's name as part of a file name that the read-me's commands have in quotes: nothing
    /// a folder or a shell would take as its own. (The name can come from another device's stamps.)
    private static func fileName(_ authority: String) -> String {
        String(String.UnicodeScalarView(authority.unicodeScalars.map {
            CharacterSet(charactersIn: "/:\"\\$`!").union(.controlCharacters).union(.newlines).contains($0) ? "-" : $0
        }))
    }

    /// The same for `-untrusted`, which openssl takes as a list, apart at spaces and commas (the
    /// LibreSSL in macOS doesn't).
    private static func listName(_ name: String) -> String {
        name.components(separatedBy: CharacterSet(charactersIn: ",").union(.whitespacesAndNewlines)).filter { !$0.isEmpty }.joined(separator: "-")
    }

    private static func writeStamps(_ stamps: [StampRecord], to folder: URL, anchors: [SecCertificate]?) throws -> [StampFile] {
        var used: Set<String> = []
        return try stamps.map { record in
            let plain = fileName(record.authority)
            var name = plain
            var n = 2
            while used.contains(listName(name)) { name = "\(plain) \(n)"; n += 1 }
            used.insert(listName(name))
            let file = "Zeitstempel – \(name).tsr", certificates = "Zertifikate-\(listName(name)).pem"
            try record.response.write(to: folder.appendingPathComponent(file))
            let verification = record.verify(anchors: anchors)
            var rootName: String?, rootFingerprint: String?
            if let verification {
                let certs = verification.embedded.isEmpty ? verification.chain : verification.embedded
                try Data(RFC3161.pem(certs).utf8).write(to: folder.appendingPathComponent(certificates))
            }
            if let chain = verification?.chain, !chain.isEmpty {
                if let root = chain.last, let certificate = SecCertificateCreateWithData(nil, root as CFData) {
                    rootName = SecCertificateCopySubjectSummary(certificate) as String?
                    rootFingerprint = root.sha256.map { String(format: "%02X", $0) }.joined(separator: ":")
                }
            }
            return StampFile(record: record, file: file, certificates: certificates, verification: verification,
                             rootName: rootName, rootFingerprint: rootFingerprint)
        }
    }

    private static func sign(_ file: URL, with signer: Signer?, into folder: URL) async -> DetachedSignature? {
        guard let signer, let signature = try? await signer.sign(file) else { return nil }
        for item in signature.files { try? item.data.write(to: folder.appendingPathComponent(item.name)) }
        return signature
    }

    private static func stampParagraph(_ stamps: [StampFile], what: String) -> String {
        guard !stamps.isEmpty else {
            return "Für \(what) gibt es noch keinen Zeitstempel.\n\n"
        }
        var text = stamps.count == 1
            ? "Ein unabhängiger Zeitstempeldienst hat mit seiner digitalen Unterschrift bestätigt, dass es\n\(what) zu folgendem Zeitpunkt gab:\n\n"
            : "Unabhängige Zeitstempeldienste haben mit ihrer digitalen Unterschrift bestätigt, dass es\n\(what) zu folgenden Zeitpunkten gab:\n\n"
        for stamp in stamps {
            text += "  • \(stamp.record.authority): \(long(stamp.verification?.time ?? stamp.record.time))\n"
        }
        text += "\nDie Dienste haben dabei nur die Prüfsumme gesehen, nie den Text.\n\n"
        return text
    }

    private static let howTo = """
    Dafür genügt das Terminal auf einem Mac oder unter Linux. Alle Befehle werden in diesem
    Ordner ausgeführt (im Terminal „cd “ tippen, den Ordner ins Fenster ziehen, Return).


    """

    private static func checkSteps(_ stamps: [StampFile], data: String, first: Int) -> String {
        guard !stamps.isEmpty else { return "" }
        var text = "\(first). Die Zeitstempel gelten für „\(data)“ und sind echt:\n"
        for stamp in stamps {
            text += "     openssl ts -verify -data \"\(data)\" -in \"\(stamp.file)\" -CAfile /etc/ssl/cert.pem -untrusted \"\(stamp.certificates)\"\n"
        }
        text += """
           Es muss jeweils „Verification: OK“ erscheinen. Den bestätigten Zeitpunkt zeigt:
             openssl ts -reply -in "\(stamps[0].file)" -text
           /etc/ssl/cert.pem enthält die Wurzelzertifikate des Systems (unter Linux je nach
           System z. B. /etc/ssl/certs/ca-certificates.crt). Welches Wurzelzertifikat jeder Dienst
           verwendet, steht unten unter „Technische Angaben“.
           Meldet openssl einen „ess signing certificate error“, ist es für diesen Stempel zu alt:
           Das betrifft das in macOS eingebaute openssl (LibreSSL) bei manchen Diensten. Nehmen
           Sie dann OpenSSL ab Version 1.1 (unter Linux vorinstalliert, auf dem Mac z. B. über
           Homebrew: „brew install openssl“).


        """
        return text
    }

    private static func technicalStamps(_ stamps: [StampFile]) -> String {
        var text = ""
        for stamp in stamps {
            text += "Zeitstempel \(stamp.record.authority) (RFC 3161): \(stamp.file)"
            if let verification = stamp.verification {
                text += ", Seriennummer \(verification.serial), ausgestellt von „\(verification.signer)“"
            }
            if let root = stamp.rootName, let print = stamp.rootFingerprint {
                text += "\n  Wurzelzertifikat: „\(root)“, SHA-256-Fingerabdruck\n  \(print)"
            }
            text += "\n"
        }
        return text
    }

    static func describe(_ info: SignatureInfo) -> String {
        switch info.state {
        case .good: "gültig"
        case .unknownKey: "gültig, Schlüssel nicht hinterlegt"
        case .expired: "gültig, Schlüssel inzwischen abgelaufen"
        case .bad: "UNGÜLTIG"
        case .cannotCheck: "auf diesem Gerät nicht prüfbar"
        case .unsigned: "nicht signiert"
        }
    }

    private static func heading(_ title: String, _ underline: Character) -> String {
        title + "\n" + String(repeating: underline, count: title.count) + "\n\n"
    }

    static func long(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "EEEE, d. MMMM yyyy, HH:mm:ss 'Uhr' (zzz)"
        return formatter.string(from: date)
    }
}
