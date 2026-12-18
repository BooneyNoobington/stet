import SwiftUI
import ZadurKit

// The question about a server's certificate (`CertificateQuestion`, shared with the Mac) as a
// sheet over whatever needs the server.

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

    var body: some View {
        NavigationStack {
            Form {
                CertificateQuestion(untrusted: untrusted)
                Section {
                    Button(untrusted.trustTitle, role: untrusted.change == nil ? nil : .destructive) { model.trustCertificate() }
                } footer: {
                    Text(untrusted.trustNote)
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
