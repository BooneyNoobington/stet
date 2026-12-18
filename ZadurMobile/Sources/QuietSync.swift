import Network
import UIKit
import ZadurKit

// Syncing by itself, with the Mac's rules (DESIGN.md §13): all of it when a book opens (or the
// writer comes back to the app), only sending after a version is saved, when the book is closed
// and when the app is left. It goes on beside the writing and never asks anything: what needs
// the writer shows below the contents, and "Abgleichen" does it.

/// How the open book stands to its server.
enum ServerState: Equatable {
    /// No server, or not looked at yet.
    case unknown
    case syncing
    case done(Date)
    /// The server has versions from another device; "Abgleichen" brings them in.
    case hasNew
    /// Both sides have new versions of the main version.
    case needsMerge
    case needsLogin
    /// The book names a server nobody has agreed to on this device.
    case untrusted
    /// The server's certificate isn't one this device or the writer trusts.
    case untrustedCertificate(String)
    case unreachable(String)
    case problem(String)

    /// After a sync that didn't go through.
    init(_ error: Error) {
        let reason = error.localizedDescription
        self = switch error {
        case is LoginError: .needsLogin
        case is UntrustedCertificate: .untrustedCertificate(reason)
        case is ServerUnreachable: .unreachable(reason)
        default: .problem(reason)
        }
    }
}

/// Does what's to sync one after the other, whichever book is open by then.
@MainActor
final class QuietSync {
    struct Request {
        var book: MobileBook
        /// Also bring in what the server has new, not only send.
        var bringsIn: Bool
    }

    private let work: (Request, Cancellation) async -> Void
    private var waiting: [Request] = []
    private var running: (url: URL, cancellation: Cancellation)?
    private var runner: Task<Void, Never>?
    private var pauses = 0

    init(_ work: @escaping (Request, Cancellation) async -> Void) { self.work = work }

    /// Syncs `book` as soon as it's its turn.
    func request(_ book: MobileBook, bringsIn: Bool) {
        if let index = waiting.firstIndex(where: { $0.book.url == book.url }) {
            waiting[index] = Request(book: book, bringsIn: bringsIn || waiting[index].bringsIn)
        } else {
            waiting.append(Request(book: book, bringsIn: bringsIn))
        }
        start()
    }

    private func start() {
        guard runner == nil, pauses == 0, !waiting.isEmpty else { return }
        // Leaving the app doesn't cut it off: iOS gives it a little more time.
        let time = BackgroundTime("Abgleichen") { [weak self] in self?.running?.cancellation.cancel() }
        runner = Task {
            while pauses == 0, !waiting.isEmpty {
                let request = waiting.removeFirst(), cancellation = Cancellation()
                running = (request.book.url, cancellation)
                await work(request, cancellation)
                running = nil
            }
            runner = nil
            time.end()
        }
    }

    /// Runs `action` while nothing syncs by itself: what talks to the server on the writer's
    /// word (`cancelling`: it doesn't wait for what's going on), or copies a whole book.
    func alone<T>(cancelling: Bool, _ action: () async throws -> T) async rethrows -> T {
        pauses += 1
        defer {
            pauses -= 1
            start()
        }
        if cancelling { running?.cancellation.cancel() }
        await runner?.value
        return try await action()
    }

    /// Leaves the book at `url` alone from now on. With `patience`, what's going on may finish.
    func stop(_ url: URL, patience: Duration = .zero) async {
        let end = ContinuousClock.now + patience
        func isConcerned() -> Bool { running?.url == url || waiting.contains { $0.book.url == url } }
        while isConcerned(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(50)) }
        waiting.removeAll { $0.book.url == url }
        guard running?.url == url else { return }
        running?.cancellation.cancel()
        await runner?.value
    }

    /// Waits until there's nothing left to do (for tests).
    func finish() async { await runner?.value }
}

/// Whether the device is on any network, and when it is again.
@MainActor
final class NetworkWatch {
    private let monitor = NWPathMonitor()
    private(set) var isOnline = true

    init(_ changed: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status != .unsatisfied
            Task { @MainActor in
                self?.isOnline = isOnline
                if isOnline { changed() }
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }
}

extension AppModel {
    // MARK: When

    /// A look at the server this recent is enough when the app comes back.
    private static let freshness: TimeInterval = 60

    /// The book was opened, the writer is back, or the device is online again: the whole sync.
    func syncByItself() {
        guard syncsByItself, let book, hasServer else { return }
        var isFresh = false
        if let last = book.lastContact, Date().timeIntervalSince(last) < Self.freshness {
            if serverState == .unknown { serverState = .done(last) }
            if case .unreachable = serverState {} else { isFresh = true }
        }
        quiet.request(book, bringsIn: !isFresh)  // what isn't sent yet goes in any case
    }

    /// The book has something new for the server.
    func sendByItself() {
        guard syncsByItself, let book, hasServer else { return }
        quiet.request(book, bringsIn: false)
    }

    func cameBack() {
        guard isAway else { return }
        isAway = false
        syncByItself()
    }

    /// The device is on another network, or on one again.
    func networkChanged() {
        if case .unreachable = serverState, !isAway { syncByItself() }
    }

    // MARK: What

    /// One sync by itself. Its state only shows while its book is open.
    func syncQuietly(_ request: QuietSync.Request, _ cancellation: Cancellation) async {
        let book = request.book
        func show(_ state: ServerState) { if self.book === book { serverState = state } }
        // Books that came over SSH need their HTTPS address first ("Abgleichen" asks for it).
        guard syncsByItself, let address = book.server, !ServerSheet.isSSH(address) else { return }
        guard book.serverAddresses.allSatisfy(ServerTrust.store.isTrusted) else { return show(.untrusted) }
        // A merge being decided goes on from the versions as they are.
        if self.book === book, openMerge != nil { return }
        if !request.bringsIn, await book.isAllSent() { return }
        guard network.isOnline else { return show(.unreachable("Dieses \(Self.deviceName) ist gerade mit keinem Netz verbunden.")) }
        show(.syncing)
        let credentials = credentials(for: address), author = author, start = Date()
        do {
            try await book.look(author: author, context: RemoteContext(credentials: credentials, cancellation: cancellation))
            try cancellation.check()
            var arrival = MobileBook.Arrival()
            if request.bringsIn, self.book === book { arrival = try await bringIn(book) }
            try cancellation.check()
            let sent = try await book.sendBeside(context: RemoteContext(credentials: credentials, cancellation: cancellation))
            record(String(format: "Von selbst abgeglichen%@: %.3f s", sent ? ", gesendet" : "", Date().timeIntervalSince(start)))
            let standing = await book.standing()
            guard self.book === book else { return }
            await refreshVersions()
            show(standing.needsMerge ? .needsMerge : standing.serverHasNew ? .hasNew : standing.warning.map(ServerState.problem) ?? .done(Date()))
            if let news = Self.news(arrival), !busy { say(news) }
        } catch is CancellationError {
            show(book.lastContact.map(ServerState.done) ?? .unknown)
        } catch {
            record("Nicht von selbst abgeglichen: \((error as? ServerUnreachable)?.detail ?? error.localizedDescription)")
            show(ServerState(error))
        }
    }

    /// Brings in what's simply ahead on the server. The open version's files change only while
    /// nothing would be lost or pulled from under the writer's hands: everything written is in a
    /// version, and no sheet is open. Otherwise the new versions wait for "Abgleichen".
    private func bringIn(_ book: MobileBook) async throws -> MobileBook.Arrival {
        let author = author, changesFiles = await book.isOpenVersionBehind()
        if changesFiles {
            guard !isCoveredBySheet, !(await hasUnsavedChanges()) else { return .init() }
        }
        let arrival = try await bringingIn(changesFiles: changesFiles) { () -> MobileBook.Arrival? in
            // Once more, now that nothing else can come in between.
            if changesFiles {
                await settleEditor()
                guard !(await hasUnsavedChanges()) else { return nil }
            } else {
                guard !(await book.isOpenVersionBehind()) else { return nil }
            }
            guard self.book === book, openMerge == nil else { return nil }
            let arrival = try await book.bringIn(author: author)
            if changesFiles {
                try await show(book)
                await reloadEditor()
            }
            return arrival
        }
        return arrival ?? .init()
    }

    private var isCoveredBySheet: Bool {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
            .contains { $0.presentedViewController != nil }
    }

    /// What to say of what came in; nil for nothing.
    static func news(_ arrival: MobileBook.Arrival) -> String? {
        var parts: [String] = []
        if arrival.versions > 0 { parts.append(arrival.versions == 1 ? "1 neue Version" : "\(arrival.versions) neue Versionen") }
        if !arrival.experiments.isEmpty { parts.append(arrival.experiments.count == 1 ? "1 Experiment" : "\(arrival.experiments.count) Experimente") }
        return parts.isEmpty ? nil : parts.joined(separator: " und ") + " vom Server übernommen."
    }

    // MARK: How it shows

    /// Beside the book's words, below the contents.
    var serverNote: String? {
        switch serverState {
        case .syncing: "wird abgeglichen …"
        case .done(let date): "abgeglichen " + Self.when(date)
        case .unreachable: "Server nicht erreichbar"
        default: nil
        }
    }

    /// What "Abgleichen" would do now, if it needs the writer.
    var serverTaskNote: (text: String, symbol: String)? {
        switch serverState {
        case .hasNew: ("Neues vom Server holen", "arrow.down.circle")
        case .needsMerge: ("Mit dem Server zusammenführen", "arrow.triangle.merge")
        case .needsLogin: ("Beim Server anmelden", "person.crop.circle.badge.exclamationmark")
        case .untrusted: ("Server bestätigen", "questionmark.circle")
        case .untrustedCertificate: ("Zertifikat prüfen", "lock.trianglebadge.exclamationmark")
        case .problem: ("Nicht alles abgeglichen", "exclamationmark.triangle")
        default: nil
        }
    }

    /// The whole story, in the menu behind "Abgleichen".
    var serverDetail: String {
        switch serverState {
        case .unknown: serverAddress ?? ""
        case .syncing: "Wird abgeglichen …"
        case .done(let date): "Abgeglichen \(Self.when(date))"
        case .hasNew: "Auf dem Server gibt es neue Versionen."
        case .needsMerge: "Hier und auf dem Server gibt es neue Versionen."
        case .needsLogin: "Der Server will eine Anmeldung."
        case .untrusted: "Dieses \(Self.deviceName) kennt den Server noch nicht."
        case .untrustedCertificate(let reason), .unreachable(let reason), .problem(let reason): reason
        }
    }

    private static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? "um " + date.formatted(date: .omitted, time: .shortened) : "am " + date.formatted(date: .numeric, time: .shortened)
    }
}
