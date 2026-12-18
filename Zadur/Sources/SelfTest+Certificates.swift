import Foundation
import ZadurCore

/// The way from a refused certificate to a synced book, through the app itself.
extension SelfTest {
    /// `address`: an empty repository on a test server over HTTPS with a certificate of its own
    /// (ZadurMobile/TestServer/http_backend.py), with the login "autorin" / "Lichtung-42".
    @MainActor
    static func runCertificates(address: String) async {
        var report: [String: Any] = [:]
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) {
            report[name] = ok
            if !ok { failures.append(name) }
        }
        let work = temporaryFolder("ZadurCertificateTest")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        ServerCertificates.store = MemoryServerCertificates()

        let model = AppModel.shared
        await model.editor.waitUntilReady()
        let login = ServerLogin(user: "autorin", password: "Lichtung-42")
        guard let book = try? await Book.create(at: work.appendingPathComponent("Zertifikat.crea"), title: "Zertifikat", author: "Test") else {
            finish(report, failures: ["setup"])
        }
        _ = try? await book.saveVersion()
        await model.open(book.url)
        guard let session = model.session else { finish(report, failures: ["opened"]) }

        // The server sheet: asks, and goes on once the writer agrees.
        guard case .failure(SyncError.untrustedCertificate(let first)) = await session.checkServer(address, login: login) else {
            finish(report, failures: ["asksBeforeConnecting"])
        }
        check(first.change == nil, "asksAsOnFirstContact")
        ServerCertificates.agree(to: first.certificate, for: first.server)
        if case .success(.empty) = await session.checkServer(address, login: login) { check(true, "agreedAndChecked") } else { check(false, "agreedAndChecked") }
        check(await session.connectServer(address, login: login) == nil, "connected")
        await session.syncNow()
        if case .done = session.syncState { check(true, "synced") } else { check(false, "synced") }

        // Taken back in the settings: the next sync asks with the banner, and agreeing goes on with it.
        ServerCertificates.forget(first.server)
        await session.syncNow()
        check(session.syncState == .untrustedCertificate(first) && session.sheet == nil, "syncingOnlyShowsABanner")
        session.sheet = .certificate(first)
        await session.trustCertificate(first)
        if case .done = session.syncState { check(session.sheet == nil, "syncedAfterAgreeing") } else { check(false, "syncedAfterAgreeing") }

        // Fetching the book, as on another Mac.
        ServerCertificates.forget(first.server)
        let place = work.appendingPathComponent("Geholt.crea")
        await model.fetchBook(from: address, to: place, key: nil, login: login)
        check(model.fetchQuestion?.untrusted == first && model.errorMessage == nil, "fetchingAsks")
        if let question = model.fetchQuestion { await model.trustAndFetch(question) }
        check(model.fetchQuestion == nil && model.session?.book.url.lastPathComponent == "Geholt.crea", "fetchedAfterAgreeing")
        await model.closeBook()
        finish(report, failures: failures)
    }
}
