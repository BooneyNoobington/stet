import SwiftUI
import ZadurKit

// A server's certificate this device doesn't trust: shown once, with what to compare, and kept
// for that server if the writer agrees (`ServerCertificates`). Most private servers come with
// one they made out themselves.

extension View {
    /// The sheet that asks about a server's certificate, on the view that is in front: the book,
    /// or the server or login sheet over it (`active`).
    func certificateSheet(active: Bool = true) -> some View { modifier(CertificateSheetModifier(active: active)) }
}

private struct CertificateSheetModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    let active: Bool

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { active ? model.untrustedCertificate : nil }, set: { if $0 == nil, active { model.untrustedCertificate = nil } }),
                      onDismiss: { Task { await model.certificateSheetClosed() } }) { CertificateSheet(untrusted: $0) }
    }
}

struct CertificateSheet: View {
    @Environment(AppModel.self) private var model
    let untrusted: UntrustedCertificate

    private var certificate: ServerCertificate { untrusted.certificate }
    private var device: String { AppModel.deviceName }

    private var explanation: String {
        switch untrusted.change {
        case nil where certificate.isSelfIssued:
            "\(untrusted.server) hat sein Zertifikat selbst ausgestellt. Bei einem eigenen Server ist das üblich. Dieses \(device) kann dann aber nicht von sich aus erkennen, ob wirklich dein Server antwortet. Vergleiche deshalb einmal den Fingerabdruck."
        case nil:
            "Dieses \(device) vertraut dem Zertifikat von \(untrusted.server) nicht und kann deshalb nicht erkennen, ob wirklich dein Server antwortet. Vergleiche den Fingerabdruck."
        case .some(let change) where change.before == nil:
            "Bisher hatte \(untrusted.server) ein Zertifikat, dem dieses \(device) von sich aus vertraut. Dieses hier gehört nicht dazu. Das passiert in einem WLAN mit Anmeldeseite, etwa im Hotel oder im Zug, oder wenn auf dem Server etwas geändert wurde. Es kann auch heißen, dass sich jemand dazwischengeschaltet hat. Vertrau ihm nur, wenn du den Grund kennst."
        case .some:
            "\(untrusted.server) weist sich mit einem anderen Zertifikat aus als dem, dem du vertraut hast. Das ist in Ordnung, wenn der Server ein neues bekommen hat. Sonst könnte sich jemand dazwischengeschaltet haben. Vertrau ihm nur, wenn der neue Fingerabdruck zu deinem Server gehört."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if untrusted.change != nil {
                        Label("Anderes Zertifikat als bisher", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline).foregroundStyle(.orange)
                    }
                    Text(explanation)
                } footer: {
                    Text("Solange du nicht zustimmst, bekommt der Server weder deinen Text noch dein Passwort.")
                }

                Section {
                    Fingerprint(certificate)
                } header: {
                    Text("Fingerabdruck (SHA-256)")
                } footer: {
                    Text("Betreut jemand anders den Server, frag dort nach dem Fingerabdruck. Auf dem Server selbst zeigt ihn dieser Befehl, mit dem Namen der Zertifikatsdatei am Ende:\nopenssl x509 -noout -fingerprint -sha256 -in cert.pem")
                }

                if let before = untrusted.change?.before {
                    Section("Bisheriger Fingerabdruck") { Fingerprint(before).foregroundStyle(.secondary) }
                }

                Section {
                    CertificateFacts(certificate: certificate, host: untrusted.host)
                } header: {
                    Text("Zertifikat")
                } footer: {
                    // Made out by an authority of its own, and nothing else wrong with it.
                    if !certificate.isSelfIssued, certificate.flaws(for: untrusted.host).isEmpty {
                        Text("Die Stelle „\(certificate.issuer)“ kennt dieses \(device) nicht. Ist es deine eigene, kannst du ihr Wurzelzertifikat als Profil installieren. Dann fragt Zadur auch nach einer Erneuerung nicht mehr.")
                    }
                }

                Section {
                    Button(untrusted.change == nil ? "Diesem Zertifikat vertrauen" : "Dem neuen Zertifikat vertrauen",
                           role: untrusted.change == nil ? nil : .destructive) { model.trustCertificate() }
                } footer: {
                    Text("Gilt für alle Bücher auf \(untrusted.server). In den Einstellungen kannst du es zurücknehmen.")
                }
            }
            .navigationTitle("Zertifikat prüfen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { model.untrustedCertificate = nil } }
            }
        }
    }
}

/// Who it's for, who made it out, and until when; in orange what doesn't fit.
private struct CertificateFacts: View {
    let certificate: ServerCertificate
    /// nil: only what it says, not whether it fits.
    var host: String?

    var body: some View {
        let flaws = host.map { certificate.flaws(for: $0) } ?? []
        row("Ausgestellt für", certificate.names.isEmpty ? certificate.subject : certificate.names.joined(separator: ", "),
            flaws.contains(.otherName) ? "nicht für \(host ?? "")" : nil)
        row("Ausgestellt von", certificate.isSelfIssued ? "vom Server selbst" : certificate.issuer)
        row("Gültig", certificate.validFrom.formatted(date: .numeric, time: .omitted) + " bis " + certificate.validUntil.formatted(date: .numeric, time: .omitted),
            flaws.contains(.expired) ? "abgelaufen" : flaws.contains(.notYetValid) ? "noch nicht gültig" : nil)
    }

    private func row(_ title: String, _ value: String, _ flaw: String? = nil) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(value.isEmpty ? "keine Angabe" : value).lineLimit(4)
                if let flaw { Text(flaw).foregroundStyle(.orange) }
            }
            .multilineTextAlignment(.trailing)
        }
    }
}

/// Four rows of eight pairs, so two can be compared by eye.
private struct Fingerprint: View {
    private let rows: [String]

    init(_ certificate: ServerCertificate) {
        let pairs = certificate.fingerprint.split(separator: ":")
        rows = stride(from: 0, to: pairs.count, by: 8).map { pairs[$0..<min($0 + 8, pairs.count)].joined(separator: " ") }
    }

    var body: some View {
        Text(rows.joined(separator: "\n"))
            .font(.callout.monospaced())
            .lineSpacing(4)
            .textSelection(.enabled)
            .accessibilityLabel(rows.joined(separator: ", "))
    }
}

/// In the settings: the certificates the writer agreed to, to take it back.
struct CertificateList: View {
    @State private var agreed = ServerCertificates.agreed

    var body: some View {
        Form {
            ForEach(agreed, id: \.server) { item in
                Section {
                    Fingerprint(item.certificate)
                    CertificateFacts(certificate: item.certificate)
                    Button("Nicht mehr vertrauen", role: .destructive) {
                        ServerCertificates.forget(item.server)
                        agreed = ServerCertificates.agreed
                    }
                } header: {
                    Text(item.server).textCase(nil)
                } footer: {
                    Text("Zugestimmt am \(item.since.formatted(date: .numeric, time: .shortened))")
                }
            }
        }
        .overlay {
            if agreed.isEmpty { ContentUnavailableView("Keine Zertifikate", systemImage: "lock", description: Text("Hier stehen Server, deren Zertifikat du selbst zugestimmt hast.")) }
        }
        .navigationTitle("Zertifikate")
        .navigationBarTitleDisplayMode(.inline)
    }
}
