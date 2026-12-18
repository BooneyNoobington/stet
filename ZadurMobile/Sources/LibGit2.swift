import Clibgit2
import Foundation
import ZadurKit

// A thin Swift layer over libgit2 for the spike: exactly what Zadur mobile needs to clone a book,
// save versions, send them and bring in the server's. All calls block; run them off the main actor.

struct LibGit2Error: Error, LocalizedError {
    let code: Int32
    let operation: String
    let message: String

    var errorDescription: String? { "git \(operation): \(message) (\(code))" }
}

enum LibGit2 {
    /// libgit2 has to be set up once per process.
    static let setUp: Void = {
        git_libgit2_init()
        setTimeouts(connecting: 10, waiting: 60)
    }()

    /// How long a server may take to answer (seconds), at first and later on. Without it libgit2
    /// waits 75 seconds for a server that isn't there, and for ever once it has connected.
    static func setTimeouts(connecting: Double, waiting: Double) {
        zadur_set_server_timeouts(Int32(connecting * 1000), Int32(waiting * 1000))
    }

    static var version: String {
        var major: Int32 = 0, minor: Int32 = 0, revision: Int32 = 0
        git_libgit2_version(&major, &minor, &revision)
        return "\(major).\(minor).\(revision)"
    }

    static func check(_ code: Int32, _ operation: String) throws {
        guard code < 0 else { return }
        throw error(code, operation)
    }

    static func error(_ code: Int32, _ operation: String, detail: String? = nil) -> LibGit2Error {
        let last = git_error_last().flatMap { $0.pointee.message.map { String(cString: $0) } }
        let message = [detail, last].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " – ")
        return LibGit2Error(code: code, operation: operation, message: message.isEmpty ? "unbekannter Fehler" : message)
    }
}

/// How this device logs in to the server over HTTP(S). There's no SSH: libgit2 is built without
/// it, so the app's only encryption is Apple's (scripts/build-libgit2-ios.sh).
struct GitCredentials {
    var userName: String?
    /// Password or access token.
    var password: String?
}

/// Who a version is by. iOS has no git config, so the app says it for every version.
struct Author: Equatable {
    var name: String
    var email: String

    /// nil unless both are there: git needs a name and an address.
    init?(name: String, email: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !email.isEmpty else { return nil }
        self.name = name
        self.email = email
    }

    /// The address of versions nobody has put their name to, as on a Mac without a git identity.
    static let placeholderEmail = "zadur@localhost"

    static func fallback(_ name: String) -> Author { Author(name: name, email: placeholderEmail) ?? Author(name: "Zadur", email: placeholderEmail)! }
}

/// Ends what is being fetched or sent, from any thread: as soon as the server sends something, or
/// at the latest when it has had its time (`LibGit2.setTimeouts`).
final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
    func check() throws { if isCancelled { throw CancellationError() } }
}

/// State shared with libgit2's C callbacks during one network operation.
final class RemoteContext {
    let credentials: GitCredentials
    private let cancellation: Cancellation
    /// The server's address, for the server's name in messages.
    var address: String?
    private(set) var credentialRequests = 0
    private var passwordsGiven = 0
    /// Set when the server wants a name and password this device hasn't got, or refused them.
    private(set) var loginProblem: LoginError.Problem?
    /// The server's TLS certificate, if neither this device nor the writer trusts it.
    private(set) var untrusted: UntrustedCertificate?
    private(set) var failure: String?
    private(set) var rejectedRefs: [String] = []
    private(set) var receivedObjects = 0
    private(set) var receivedBytes = 0

    init(credentials: GitCredentials = GitCredentials(), cancellation: Cancellation = Cancellation()) {
        self.credentials = credentials
        self.cancellation = cancellation
    }

    /// What libgit2's progress callbacks return: less than zero ends the operation.
    private static func goesOn(_ payload: UnsafeMutableRawPointer?) -> Int32 {
        guard let payload else { return 0 }
        return Unmanaged<RemoteContext>.fromOpaque(payload).takeUnretainedValue().cancellation.isCancelled ? GIT_EUSER.rawValue : 0
    }

    func install(_ callbacks: inout git_remote_callbacks) {
        callbacks.payload = Unmanaged.passUnretained(self).toOpaque()
        callbacks.credentials = { out, _, userFromURL, allowed, payload in
            guard let out, let payload else { return -1 }
            let context = Unmanaged<RemoteContext>.fromOpaque(payload).takeUnretainedValue()
            return context.credential(out, userFromURL.map { String(cString: $0) }, allowed)
        }
        callbacks.certificate_check = { cert, valid, host, payload in
            guard let cert, let payload else { return -1 }
            let context = Unmanaged<RemoteContext>.fromOpaque(payload).takeUnretainedValue()
            return context.checkCertificate(cert, valid: valid != 0, host: host.map { String(cString: $0) } ?? "")
        }
        callbacks.transfer_progress = { stats, payload in
            guard let stats, let payload else { return 0 }
            let context = Unmanaged<RemoteContext>.fromOpaque(payload).takeUnretainedValue()
            context.receivedObjects = Int(stats.pointee.received_objects)
            context.receivedBytes = Int(stats.pointee.received_bytes)
            return RemoteContext.goesOn(payload)
        }
        callbacks.sideband_progress = { _, _, payload in RemoteContext.goesOn(payload) }
        callbacks.pack_progress = { _, _, _, payload in RemoteContext.goesOn(payload) }
        callbacks.push_transfer_progress = { _, _, _, payload in RemoteContext.goesOn(payload) }
        callbacks.push_update_reference = { refname, status, payload in
            guard let payload, let status else { return 0 }
            let context = Unmanaged<RemoteContext>.fromOpaque(payload).takeUnretainedValue()
            context.rejectedRefs.append("\(refname.map { String(cString: $0) } ?? "?"): \(String(cString: status))")
            return 0
        }
    }

    private func credential(_ out: UnsafeMutablePointer<UnsafeMutablePointer<git_credential>?>, _ userFromURL: String?, _ allowed: UInt32) -> Int32 {
        credentialRequests += 1
        // libgit2 asks again after a refused login; don't loop forever.
        guard credentialRequests <= 4 else {
            failure = "Der Server hat die Anmeldung abgelehnt."
            return GIT_EAUTH.rawValue
        }
        if allowed & GIT_CREDENTIAL_USERPASS_PLAINTEXT.rawValue != 0 {
            // Asked again means refused: trying the same password again won't help.
            passwordsGiven += 1
            guard let password = credentials.password, !password.isEmpty else {
                loginProblem = .missing
                return GIT_EAUTH.rawValue
            }
            guard passwordsGiven == 1 else {
                loginProblem = .refused
                return GIT_EAUTH.rawValue
            }
            return git_credential_userpass_plaintext_new(out, credentials.userName ?? userFromURL ?? "", password)
        }
        failure = "Keine passende Anmeldung (Server will Typen \(allowed))."
        return GIT_PASSTHROUGH.rawValue
    }

    /// TLS: SecureTransport has checked the chain and the name against the device's trust store
    /// (`valid`). If it doesn't trust the certificate, the writer may have (`ServerCertificates`).
    /// Called before anything is sent: refused here, the server gets neither login nor text.
    private func checkCertificate(_ cert: UnsafeMutablePointer<git_cert>, valid: Bool, host: String) -> Int32 {
        let server = serverName(of: host)
        if valid {
            ServerCertificates.trustedByDevice(for: server)
            return 0
        }
        guard cert.pointee.cert_type == GIT_CERT_X509 else { return GIT_ECERTIFICATE.rawValue }
        let x509 = UnsafeMutableRawPointer(cert).assumingMemoryBound(to: git_cert_x509.self).pointee
        guard let data = x509.data, let certificate = ServerCertificate(der: Data(bytes: data, count: x509.len)) else {
            failure = "Das Zertifikat von \(server) lässt sich nicht lesen."
            return GIT_ECERTIFICATE.rawValue
        }
        switch ServerCertificates.check(certificate, for: server) {
        case .fine: return 0
        case .unknown: untrusted = UntrustedCertificate(server: server, host: host, certificate: certificate, change: nil)
        case .changed(let before): untrusted = UntrustedCertificate(server: server, host: host, certificate: certificate, change: .init(before: before))
        }
        return GIT_ECERTIFICATE.rawValue
    }

    /// `host` with the address's port, unless it's the usual one; alone, if the server passed
    /// the device on to another host.
    private func serverName(of host: String) -> String {
        let brackets = CharacterSet(charactersIn: "[]")
        guard let server = address.flatMap(ServerLogins.server(of:)),
              server.host.trimmingCharacters(in: brackets) == host.lowercased().trimmingCharacters(in: brackets) else { return host.lowercased() }
        return server.name
    }

    func check(_ code: Int32, _ operation: String) throws {
        guard code < 0 else { return }
        let failed = git_error_last()?.pointee.klass
        try cancellation.check()
        if let loginProblem {
            throw LoginError(problem: loginProblem, server: address.flatMap(ServerLogins.server(of:))?.name ?? "Der Server")
        }
        if let untrusted { throw untrusted }
        let last = git_error_last().flatMap { $0.pointee.message.map { String(cString: $0) } } ?? ""
        let server = address.flatMap(ServerLogins.server(of:))?.name ?? "Der Server"
        if last.contains("status code: 403") { throw ServerRefusal.forbidden(server: server) }
        if last.contains("status code: 404") { throw ServerRefusal.notFound }
        if code == GIT_TIMEOUT.rawValue || last.hasPrefix("failed to connect to")
            || (failed == Int32(GIT_ERROR_NET.rawValue) && !["remote ", "server doesn't", "unexpected p"].contains(where: last.hasPrefix))
            || ["502", "503", "504"].contains(where: { last.contains("status code: \($0)") }) {
            throw ServerUnreachable(server: server, detail: last)
        }
        throw LibGit2.error(code, operation, detail: failure)
    }
}

/// Runs `body` with `strings` as a `git_strarray`.
private func withStrArray<T>(_ strings: [String], _ body: (UnsafeMutablePointer<git_strarray>) throws -> T) rethrows -> T {
    var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    defer { pointers.forEach { free($0) } }
    return try pointers.withUnsafeMutableBufferPointer { buffer in
        var array = git_strarray(strings: buffer.baseAddress, count: buffer.count)
        return try body(&array)
    }
}

extension git_oid {
    var hex: String {
        var copy = self
        return String(cString: git_oid_tostr_s(&copy))
    }
}

/// A repository (a book's working copy) opened with libgit2.
final class GitRepository {
    static let remoteName = "origin"

    private let pointer: OpaquePointer
    let directory: URL

    private init(pointer: OpaquePointer, directory: URL) {
        self.pointer = pointer
        self.directory = directory
    }

    deinit { git_repository_free(pointer) }

    static func open(_ directory: URL) throws -> GitRepository {
        _ = LibGit2.setUp
        var repository: OpaquePointer?
        try LibGit2.check(git_repository_open(&repository, directory.path), "open")
        return GitRepository(pointer: repository!, directory: directory)
    }

    /// A new repository whose first branch is `main`, as the Mac's `git init --initial-branch=main`.
    /// `bare`: one without files, as on a server.
    static func create(at directory: URL, bare: Bool = false) throws -> GitRepository {
        _ = LibGit2.setUp
        var options = git_repository_init_options()
        git_repository_init_options_init(&options, UInt32(GIT_REPOSITORY_INIT_OPTIONS_VERSION))
        options.flags = GIT_REPOSITORY_INIT_MKPATH.rawValue | (bare ? GIT_REPOSITORY_INIT_BARE.rawValue : 0)
        var repository: OpaquePointer?
        try "main".withCString { head in
            options.initial_head = head
            try LibGit2.check(git_repository_init_ext(&repository, directory.path, &options), "init")
        }
        return GitRepository(pointer: repository!, directory: directory)
    }

    static func clone(from address: String, to directory: URL, context: RemoteContext) throws -> GitRepository {
        _ = LibGit2.setUp
        var options = git_clone_options()
        git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION))
        context.address = address
        context.install(&options.fetch_opts.callbacks)
        var repository: OpaquePointer?
        try context.check(git_clone(&repository, address, directory.path, &options), "clone")
        return GitRepository(pointer: repository!, directory: directory)
    }

    // MARK: Looking

    func resolve(_ reference: String) -> git_oid? {
        var oid = git_oid()
        return git_reference_name_to_id(&oid, pointer, reference) == 0 ? oid : nil
    }

    /// What `expression` names, in git's way of writing it (`HEAD^{tree}`, `<commit>:<path>`).
    func find(_ expression: String) -> git_oid? {
        var object: OpaquePointer?
        guard git_revparse_single(&object, pointer, expression) == 0, let object else { return nil }
        defer { git_object_free(object) }
        return git_object_id(object)?.pointee
    }

    var headCommit: String? { resolve("HEAD")?.hex }

    var currentBranch: String? {
        var head: OpaquePointer?
        guard git_repository_head_detached(pointer) == 0, git_repository_head(&head, pointer) == 0, let head else { return nil }
        defer { git_reference_free(head) }
        return git_reference_shorthand(head).map { String(cString: $0) }
    }

    /// True while a merge (or similar) is unfinished.
    var isBusy: Bool { git_repository_state(pointer) != Int32(GIT_REPOSITORY_STATE_NONE.rawValue) }

    /// Changed paths in the working tree compared with HEAD, untracked files included
    /// (like `git status --porcelain --untracked-files=all`).
    func changedPaths() throws -> [String] {
        var options = git_status_options()
        git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION))
        options.show = GIT_STATUS_SHOW_INDEX_AND_WORKDIR
        options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
            | GIT_STATUS_OPT_EXCLUDE_SUBMODULES.rawValue
        var list: OpaquePointer?
        try LibGit2.check(git_status_list_new(&list, pointer, &options), "status")
        defer { git_status_list_free(list) }
        var paths: [String] = []
        for index in 0..<git_status_list_entrycount(list) {
            guard let entry = git_status_byindex(list, index)?.pointee else { continue }
            for delta in [entry.head_to_index, entry.index_to_workdir] {
                guard let delta = delta?.pointee else { continue }
                for path in [delta.old_file.path, delta.new_file.path] {
                    if let path { paths.append(String(cString: path)) }
                }
            }
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    /// The bytes of `path` in a version, or nil if it isn't there.
    func contents(of path: String, at commit: String = "HEAD") -> Data? {
        find("\(commit):\(path)").flatMap(blob)
    }

    /// The bytes of a stored file.
    func blob(_ id: git_oid) -> Data? {
        var id = id
        var blob: OpaquePointer?
        guard git_blob_lookup(&blob, pointer, &id) == 0, let blob else { return nil }
        defer { git_blob_free(blob) }
        let size = Int(git_blob_rawsize(blob))
        guard size > 0, let bytes = git_blob_rawcontent(blob) else { return Data() }
        return Data(bytes: bytes, count: size)
    }

    /// The commits reachable from any of `tips` that `hiding` doesn't have, newest first:
    /// `git log <tips> ^hiding`. With a `path`, those in which it changed and is there
    /// (`-- path`, without following renames). Tips that name nothing are left out; empty if
    /// none names a commit (no version yet).
    func log(from tips: [String] = ["HEAD"], hiding: String? = nil, path: String? = nil, limit: Int = 20) throws -> [GitCommit] {
        let starts = tips.compactMap { find($0) }
        guard !starts.isEmpty else { return [] }
        var walk: OpaquePointer?
        try LibGit2.check(git_revwalk_new(&walk, pointer), "log")
        defer { git_revwalk_free(walk) }
        git_revwalk_sorting(walk, GIT_SORT_TOPOLOGICAL.rawValue | GIT_SORT_TIME.rawValue)
        for var start in starts { try LibGit2.check(git_revwalk_push(walk, &start), "log") }
        if let hiding, var hidden = find(hiding) { try LibGit2.check(git_revwalk_hide(walk, &hidden), "log") }
        var commits: [GitCommit] = []
        var oid = git_oid()
        var looked = 0
        while commits.count < limit, looked < 20_000, git_revwalk_next(&oid, walk) == 0 {
            looked += 1
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, pointer, &oid) == 0 else { continue }
            defer { git_commit_free(commit) }
            if let path {
                guard let file = Self.entry(path, in: commit) else { continue }
                // Shown where the file differs from every parent (a merge that took one side's isn't).
                var parents: [git_oid?] = []
                for index in 0..<git_commit_parentcount(commit) {
                    var parent: OpaquePointer?
                    guard git_commit_parent(&parent, commit, index) == 0 else { continue }
                    parents.append(Self.entry(path, in: parent))
                    git_commit_free(parent)
                }
                if parents.contains(where: { $0?.hex == file.hex }) { continue }
            }
            commits.append(read(commit, oid, path: path))
        }
        return commits
    }

    /// A commit as both apps read it (ZadurKit's `GitCommit`, as the Mac's `git log` gives it).
    private func read(_ commit: OpaquePointer?, _ oid: git_oid, path: String?) -> GitCommit {
        let author = git_commit_author(commit)?.pointee
        func text(_ pointer: UnsafePointer<CChar>?) -> String { pointer.map { String(cString: $0) } ?? "" }
        var parents: [String] = []
        for index in 0..<git_commit_parentcount(commit) {
            if let id = git_commit_parent_id(commit, index) { parents.append(id.pointee.hex) }
        }
        return GitCommit(
            hash: oid.hex,
            parents: parents,
            date: Date(timeIntervalSince1970: TimeInterval(author?.when.time ?? git_commit_time(commit))),
            author: text(author?.name),
            email: text(author?.email),
            subject: text(git_commit_summary(commit)),
            body: text(git_commit_body(commit)).trimmingCharacters(in: .whitespacesAndNewlines),
            note: note(on: oid),
            path: path
        )
    }

    /// The note under `refs/notes/commits` (e.g. a timestamp), as `git log --format=%N`.
    private func note(on commit: git_oid) -> String? {
        var commit = commit
        var note: OpaquePointer?
        guard git_note_read(&note, pointer, nil, &commit) == 0 else { return nil }
        defer { git_note_free(note) }
        let text = git_note_message(note).map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// The files in `revision`'s tree, every folder deep: path → object id (`git ls-tree -r`).
    func files(at revision: String) throws -> [String: String] {
        guard var id = find("\(revision)^{tree}") else { throw LibGit2.error(-3, "ls-tree", detail: revision) }
        var tree: OpaquePointer?
        try LibGit2.check(git_tree_lookup(&tree, pointer, &id), "ls-tree")
        defer { git_tree_free(tree) }
        var files: [String: String] = [:]
        try collect(tree, prefix: "", into: &files)
        return files
    }

    private func collect(_ tree: OpaquePointer?, prefix: String, into files: inout [String: String]) throws {
        for index in 0..<git_tree_entrycount(tree) {
            guard let entry = git_tree_entry_byindex(tree, index), let id = git_tree_entry_id(entry)?.pointee else { continue }
            let path = prefix + String(cString: git_tree_entry_name(entry))
            switch git_tree_entry_type(entry) {
            case GIT_OBJECT_BLOB:
                files[path] = id.hex
            case GIT_OBJECT_TREE:
                var oid = id
                var subtree: OpaquePointer?
                try LibGit2.check(git_tree_lookup(&subtree, pointer, &oid), "ls-tree")
                defer { git_tree_free(subtree) }
                try collect(subtree, prefix: path + "/", into: &files)
            default:
                continue  // a nested repository's commit
            }
        }
    }

    /// What's missing from the history; nil if all of it is there. As the Mac's
    /// `git fsck --connectivity-only`: every version any branch, milestone, note or snapshot
    /// leads to, and every file in each of them.
    func integrityProblem() -> String? {
        guard headCommit != nil else { return nil }
        do {
            var objects: OpaquePointer?
            try LibGit2.check(git_repository_odb(&objects, pointer), "fsck")
            defer { git_odb_free(objects) }
            var walk: OpaquePointer?
            try LibGit2.check(git_revwalk_new(&walk, pointer), "fsck")
            defer { git_revwalk_free(walk) }
            try LibGit2.check(git_revwalk_push_head(walk), "fsck")
            try LibGit2.check(git_revwalk_push_glob(walk, "refs/*"), "fsck")
            var seen = Set<ObjectID>()
            var id = git_oid()
            var status = git_revwalk_next(&id, walk)
            while status == 0 {
                var commit: OpaquePointer?
                try LibGit2.check(git_commit_lookup(&commit, pointer, &id), "fsck")
                defer { git_commit_free(commit) }
                if let tree = git_commit_tree_id(commit)?.pointee { try checkTree(tree, in: objects, seen: &seen) }
                status = git_revwalk_next(&id, walk)
            }
            guard status == GIT_ITEROVER.rawValue else { throw LibGit2.error(status, "fsck") }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func checkTree(_ id: git_oid, in objects: OpaquePointer?, seen: inout Set<ObjectID>) throws {
        guard seen.insert(ObjectID(id)).inserted else { return }
        var id = id
        var tree: OpaquePointer?
        try LibGit2.check(git_tree_lookup(&tree, pointer, &id), "fsck")
        defer { git_tree_free(tree) }
        for index in 0..<git_tree_entrycount(tree) {
            guard let entry = git_tree_entry_byindex(tree, index), var child = git_tree_entry_id(entry)?.pointee else { continue }
            switch git_tree_entry_type(entry) {
            case GIT_OBJECT_TREE:
                try checkTree(child, in: objects, seen: &seen)
            case GIT_OBJECT_BLOB where seen.insert(ObjectID(child)).inserted:
                guard git_odb_exists(objects, &child) == 1 else { throw LibGit2.error(-3, "fsck", detail: "\(child.hex) fehlt") }
            default:
                continue
            }
        }
    }

    /// An object's ID to look up quickly.
    private struct ObjectID: Hashable {
        private let parts: (UInt64, UInt64, UInt32)

        init(_ id: git_oid) {
            parts = withUnsafeBytes(of: id) {
                ($0.loadUnaligned(as: UInt64.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self), $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
            }
        }

        static func == (a: ObjectID, b: ObjectID) -> Bool { a.parts == b.parts }
        func hash(into hasher: inout Hasher) { hasher.combine(parts.0) }
    }

    /// A commit's whole message, as it's stored (`git log -1 --format=%B`, untrimmed).
    func message(of revision: String) -> String? {
        guard var id = find(revision) else { return nil }
        var commit: OpaquePointer?
        guard git_commit_lookup(&commit, pointer, &id) == 0 else { return nil }
        defer { git_commit_free(commit) }
        return git_commit_message(commit).map { String(cString: $0) }
    }

    /// The stored file at `path` in a version.
    private static func entry(_ path: String, in commit: OpaquePointer?) -> git_oid? {
        var tree: OpaquePointer?
        guard git_commit_tree(&tree, commit) == 0 else { return nil }
        defer { git_tree_free(tree) }
        var entry: OpaquePointer?
        guard git_tree_entry_bypath(&entry, tree, path) == 0 else { return nil }
        defer { git_tree_entry_free(entry) }
        return git_tree_entry_id(entry)?.pointee
    }

    /// True if `ancestor` is `commit` or one of its ancestors.
    func isAncestor(_ ancestor: git_oid, of commit: git_oid) -> Bool {
        var ancestor = ancestor, commit = commit
        return git_oid_equal(&ancestor, &commit) != 0 || git_graph_descendant_of(pointer, &commit, &ancestor) == 1
    }

    // MARK: Snapshots

    /// The working tree as git would store it, built in an index of its own that is never
    /// written: the Mac's `GIT_INDEX_FILE` + `read-tree HEAD` + `add --all` + `write-tree`. The
    /// book's index, files and branches stay as they are (Crea spec §9.6).
    func workingTree() throws -> git_oid {
        let separate = try GitRepository.open(directory)  // its own index, read from disk
        var index: OpaquePointer?
        try LibGit2.check(git_repository_index(&index, separate.pointer), "snapshot")
        defer { git_index_free(index) }
        if var head = separate.find("HEAD^{tree}") {
            var tree: OpaquePointer?
            try LibGit2.check(git_tree_lookup(&tree, separate.pointer, &head), "snapshot")
            defer { git_tree_free(tree) }
            try LibGit2.check(git_index_read_tree(index, tree), "snapshot")
        }
        try LibGit2.check(git_index_add_all(index, nil, GIT_INDEX_ADD_DEFAULT.rawValue, nil, nil), "snapshot")
        try LibGit2.check(git_index_update_all(index, nil, nil, nil), "snapshot")
        var treeID = git_oid()
        try LibGit2.check(git_index_write_tree(&treeID, index), "snapshot")
        return treeID
    }

    /// A commit that no branch points to, unsigned; `setReference` names it.
    func commit(tree: git_oid, parents: [git_oid], message: String, author: Author) throws -> git_oid {
        try commit(tree: tree, parents: parents, message: message, author: author, signed: false)
    }

    /// Points `name` at `commit`, wherever it pointed before (`git update-ref`).
    func setReference(_ name: String, to commit: git_oid) throws {
        var commit = commit
        var reference: OpaquePointer?
        try LibGit2.check(git_reference_create(&reference, pointer, name, &commit, 1, nil), "update-ref")
        git_reference_free(reference)
    }

    func deleteReference(_ name: String) throws {
        try LibGit2.check(git_reference_remove(pointer, name), "update-ref -d")
    }

    // MARK: Saving versions

    /// Stages everything (`git add --all`) and commits. Returns the new commit's hash.
    func commitAll(message: String, author: Author) throws -> String {
        var index: OpaquePointer?
        try LibGit2.check(git_repository_index(&index, pointer), "index")
        defer { git_index_free(index) }
        try LibGit2.check(git_index_add_all(index, nil, GIT_INDEX_ADD_DEFAULT.rawValue, nil, nil), "add")
        try LibGit2.check(git_index_update_all(index, nil, nil, nil), "add")
        try LibGit2.check(git_index_write(index), "add")
        var treeID = git_oid()
        try LibGit2.check(git_index_write_tree(&treeID, index), "write-tree")
        let parent = resolve("HEAD")
        let commit = try commit(tree: treeID, parents: parent.map { [$0] } ?? [], message: message, author: author, signed: true)
        let subject = message.components(separatedBy: "\n").first ?? ""
        try moveHead(from: parent, to: commit, log: (parent == nil ? "commit (initial): " : "commit: ") + subject)
        return commit.hex
    }

    /// Points the current branch at a new commit, as `git commit` does: also before the first
    /// version, when the branch isn't there yet, and only if it's still where it was.
    private func moveHead(from old: git_oid?, to new: git_oid, log: String) throws {
        var head: OpaquePointer?
        try LibGit2.check(git_reference_lookup(&head, pointer, "HEAD"), "commit")
        defer { git_reference_free(head) }
        let name = git_reference_symbolic_target(head).map { String(cString: $0) } ?? "HEAD"
        var new = new
        var moved: OpaquePointer?
        if var old {
            try LibGit2.check(git_reference_create_matching(&moved, pointer, name, &new, 1, &old, log), "commit")
        } else {
            try LibGit2.check(git_reference_create(&moved, pointer, name, &new, 0, log), "commit")
        }
        git_reference_free(moved)
    }

    /// Makes a commit that no reference points to yet. `signed`: with this device's key, if the
    /// writer signs their versions (`DeviceSigning`).
    private func commit(tree treeID: git_oid, parents parentIDs: [git_oid], message: String, author: Author, signed: Bool) throws -> git_oid {
        var treeID = treeID
        var tree: OpaquePointer?
        try LibGit2.check(git_tree_lookup(&tree, pointer, &treeID), "commit")
        defer { git_tree_free(tree) }
        var parents: [OpaquePointer?] = []
        defer { parents.forEach { git_commit_free($0) } }
        for var id in parentIDs {
            var parent: OpaquePointer?
            try LibGit2.check(git_commit_lookup(&parent, pointer, &id), "commit")
            parents.append(parent)
        }
        var signature: UnsafeMutablePointer<git_signature>?
        try LibGit2.check(git_signature_now(&signature, author.name, author.email), "commit")
        defer { git_signature_free(signature) }
        var commitID = git_oid()
        // No encoding header: UTF-8 is git's default, and the Mac's commits don't carry one either.
        if signed, DeviceSigning.current != nil {
            var buffer = git_buf()
            defer { git_buf_dispose(&buffer) }
            try LibGit2.check(git_commit_create_buffer(&buffer, pointer, signature, signature, nil, message, tree, parents.count, &parents), "commit")
            let content = Data(bytes: buffer.ptr, count: buffer.size)
            if let own = DeviceSigning.signature(for: content) {
                let text = String(decoding: content, as: UTF8.self)
                try LibGit2.check(git_commit_create_with_signature(&commitID, pointer, text, own.trimmingCharacters(in: .newlines), nil), "commit")
                return commitID
            }
        }
        try LibGit2.check(git_commit_create(&commitID, pointer, nil, signature, signature, nil, message, tree, parents.count, &parents), "commit")
        return commitID
    }

    // MARK: Server

    /// Fetches the server's branches into `refs/remotes/origin/*`, its milestones, and its notes
    /// into `refs/notes/origin/*` (`BookVersions.mergeNotes` brings them into this device's), and
    /// returns the refs the server has (`refs/heads/…`, `refs/tags/…`) and the commits they name.
    /// Copies of branches the server no longer has go (`forgetBranches`, left to the caller with
    /// `prunes` false); tags stay (pruning by the tags refspec would take milestones set here and
    /// not sent yet, which is why the Mac fetches them apart).
    @discardableResult
    func fetch(context: RemoteContext, prunes: Bool = true) throws -> [String: String] {
        var remote: OpaquePointer?
        try LibGit2.check(git_remote_lookup(&remote, pointer, Self.remoteName), "fetch")
        defer { git_remote_free(remote) }
        var options = git_fetch_options()
        git_fetch_options_init(&options, UInt32(GIT_FETCH_OPTIONS_VERSION))
        context.address = git_remote_url(remote).map { String(cString: $0) }
        context.install(&options.callbacks)
        options.prune = GIT_FETCH_NO_PRUNE
        let code = withStrArray(["+refs/heads/*:refs/remotes/\(Self.remoteName)/*", "refs/tags/*:refs/tags/*",
                                 "+refs/notes/*:refs/notes/\(Self.remoteName)/*"]) {
            git_remote_fetch(remote, $0, &options, "fetch")
        }
        try context.check(code, "fetch")

        // What the server said it has, still known after the connection closed.
        var heads: UnsafeMutablePointer<UnsafePointer<git_remote_head>?>?
        var count = 0
        var there: [String: String] = [:]
        if git_remote_ls(&heads, &count, remote) == 0, let heads {
            for index in 0..<count {
                guard let head = heads[index] else { continue }
                let name = String(cString: head.pointee.name)
                if !name.hasSuffix("^{}") { there[name] = head.pointee.oid.hex }
            }
        }
        if prunes { forgetBranches(notIn: there) }
        return there
    }

    /// Drops this device's copies of branches the server no longer has.
    func forgetBranches(notIn there: [String: String]) {
        guard there.keys.contains(where: { $0.hasPrefix("refs/heads/") }) else { return }
        let tracking = "refs/remotes/\(Self.remoteName)/"
        for ref in references(matching: tracking + "*") where ref != tracking + "HEAD" {
            if there["refs/heads/" + ref.dropFirst(tracking.count)] == nil { try? deleteReference(ref) }
        }
    }

    /// Fetches the branches at `address` into `<namespace>/*`, without making it the server and
    /// without its milestones: to see what's there before using it (`MobileBook.changeServer`).
    func peek(at address: String, into namespace: String, context: RemoteContext) throws {
        var remote: OpaquePointer?
        try LibGit2.check(git_remote_create_anonymous(&remote, pointer, address), "fetch")
        defer { git_remote_free(remote) }
        var options = git_fetch_options()
        git_fetch_options_init(&options, UInt32(GIT_FETCH_OPTIONS_VERSION))
        context.address = address
        context.install(&options.callbacks)
        options.download_tags = GIT_REMOTE_DOWNLOAD_TAGS_NONE
        let code = withStrArray(["+refs/heads/*:\(namespace)/*"]) { git_remote_fetch(remote, $0, &options, nil) }
        try context.check(code, "fetch")
    }

    /// Versions `local` has that `upstream` hasn't, and the other way round.
    func aheadBehind(_ local: String, _ upstream: String) -> (ahead: Int, behind: Int)? {
        guard let ours = resolve(local), let theirs = resolve(upstream) else { return nil }
        return aheadBehind(ours, theirs)
    }

    func aheadBehind(_ ours: git_oid, _ theirs: git_oid) -> (ahead: Int, behind: Int)? {
        var ours = ours, theirs = theirs
        var ahead = 0, behind = 0
        guard git_graph_ahead_behind(&ahead, &behind, pointer, &ours, &theirs) == 0 else { return nil }
        return (ahead, behind)
    }

    /// Names the server (`origin`) of a book that has none yet.
    func addServer(_ address: String) throws {
        var remote: OpaquePointer?
        try LibGit2.check(git_remote_create(&remote, pointer, Self.remoteName, address), "remote add")
        git_remote_free(remote)
    }

    /// The server's new address; what was last seen there stays.
    func setServerAddress(_ address: String) throws {
        try LibGit2.check(git_remote_set_url(pointer, Self.remoteName, address), "remote set-url")
    }

    /// Forgets the server, and what was last seen there.
    func removeServer() throws {
        try LibGit2.check(git_remote_delete(pointer, Self.remoteName), "remote remove")
    }

    /// Makes the server's branch of the same name `branch`'s upstream, as `git push -u` does.
    func trackServer(_ branch: String) throws {
        var reference: OpaquePointer?
        try LibGit2.check(git_branch_lookup(&reference, pointer, branch, GIT_BRANCH_LOCAL), "branch")
        defer { git_reference_free(reference) }
        try LibGit2.check(git_branch_set_upstream(reference, "\(Self.remoteName)/\(branch)"), "branch")
    }

    /// The names of the references matching `glob` (`refs/remotes/origin/*`).
    func references(matching glob: String) -> [String] {
        var iterator: OpaquePointer?
        guard git_reference_iterator_glob_new(&iterator, pointer, glob) == 0 else { return [] }
        defer { git_reference_iterator_free(iterator) }
        var names: [String] = []
        var name: UnsafePointer<CChar>?
        while git_reference_next_name(&name, iterator) == 0, let name { names.append(String(cString: name)) }
        return names.sorted()
    }

    /// Where a sync fetches from and sends to: one address, unless the book's settings name
    /// another for sending.
    var serverAddresses: [String] {
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, pointer, Self.remoteName) == 0 else { return [] }
        defer { git_remote_free(remote) }
        let fetches = git_remote_url(remote).map { String(cString: $0) }, sends = git_remote_pushurl(remote).map { String(cString: $0) }
        return [fetches, sends == fetches ? nil : sends].compactMap { $0 }
    }

    /// The server's address this book came from.
    var originAddress: String? {
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, pointer, Self.remoteName) == 0 else { return nil }
        defer { git_remote_free(remote) }
        return git_remote_url(remote).map { String(cString: $0) }
    }

    /// What only this device has: versions on no branch of the server (as of the last contact),
    /// on any branch here, and changes in no version yet.
    func unsentWork() throws -> (versions: Int, unsavedChanges: Bool) {
        var walk: OpaquePointer?
        try LibGit2.check(git_revwalk_new(&walk, pointer), "log")
        defer { git_revwalk_free(walk) }
        try LibGit2.check(git_revwalk_push_glob(walk, "refs/heads/*"), "log")
        try LibGit2.check(git_revwalk_hide_glob(walk, "refs/remotes/\(Self.remoteName)/*"), "log")
        var versions = 0
        var oid = git_oid()
        while git_revwalk_next(&oid, walk) == 0 { versions += 1 }
        return (versions, try !changedPaths().isEmpty)
    }

    // MARK: Bringing in the server's versions

    /// Moves the current branch to `commit`, a later version, and the book's files with it. The
    /// files go first: should the app end in between, what's there is at worst saved again.
    /// Unsaved changes are never overwritten (it fails then).
    func moveForward(to commit: git_oid, note: String) throws {
        var commit = commit
        var target: OpaquePointer?
        try LibGit2.check(git_object_lookup(&target, pointer, &commit, GIT_OBJECT_COMMIT), "checkout")
        defer { git_object_free(target) }
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        try LibGit2.check(git_checkout_tree(pointer, target, &options), "checkout")
        var head: OpaquePointer?, moved: OpaquePointer?
        try LibGit2.check(git_repository_head(&head, pointer), "checkout")
        defer { git_reference_free(head) }
        try LibGit2.check(git_reference_set_target(&moved, head, &commit, note), "checkout")
        git_reference_free(moved)
    }

    // MARK: Branches and tags (experiments and milestones)

    /// `branch.<name>.description`, the writer's name for an experiment.
    func branchDescription(_ branch: String) -> String? {
        var config: OpaquePointer?
        guard git_repository_config_snapshot(&config, pointer) == 0 else { return nil }
        defer { git_config_free(config) }
        var value: UnsafePointer<CChar>?
        guard git_config_get_string(&value, config, "branch.\(branch).description") == 0, let value else { return nil }
        return String(cString: value)
    }

    func setBranchDescription(_ branch: String, to text: String) throws {
        var config: OpaquePointer?
        try LibGit2.check(git_repository_config(&config, pointer), "config")
        defer { git_config_free(config) }
        try LibGit2.check(git_config_set_string(config, "branch.\(branch).description", text), "config")
    }

    /// A new branch at `revision`; HEAD and the files stay.
    func createBranch(_ name: String, at revision: String) throws {
        guard var id = find("\(revision)^{commit}") else { throw LibGit2Error(code: -1, operation: "branch", message: "„\(revision)“ gibt es nicht") }
        var commit: OpaquePointer?
        try LibGit2.check(git_commit_lookup(&commit, pointer, &id), "branch")
        defer { git_commit_free(commit) }
        var branch: OpaquePointer?
        try LibGit2.check(git_branch_create(&branch, pointer, name, commit, 0), "branch")
        git_reference_free(branch)
    }

    /// Renames a branch and its settings (`git branch --move`); HEAD follows.
    func renameBranch(_ name: String, to newName: String) throws {
        var branch: OpaquePointer?
        try LibGit2.check(git_branch_lookup(&branch, pointer, name, GIT_BRANCH_LOCAL), "branch")
        defer { git_reference_free(branch) }
        var moved: OpaquePointer?
        try LibGit2.check(git_branch_move(&moved, branch, newName, 0), "branch")
        git_reference_free(moved)
    }

    /// Puts HEAD on `branch` with its files (`git switch`). Unsaved changes are never
    /// overwritten (it fails then); where the branch has the same files, they stay.
    func switchBranch(to branch: String) throws {
        let ref = "refs/heads/\(branch)"
        guard var target = resolve(ref) else { throw LibGit2Error(code: -1, operation: "switch", message: "„\(branch)“ gibt es nicht") }
        if find("HEAD^{tree}")?.hex != find("\(ref)^{tree}")?.hex {
            var object: OpaquePointer?
            try LibGit2.check(git_object_lookup(&object, pointer, &target, GIT_OBJECT_COMMIT), "switch")
            defer { git_object_free(object) }
            var options = git_checkout_options()
            git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            try LibGit2.check(git_checkout_tree(pointer, object, &options), "switch")
        }
        try LibGit2.check(git_repository_set_head(pointer, ref), "switch")
    }

    /// The tags whose names start with `prefix`, newest first. An annotated tag's message
    /// without a signature, as `git for-each-ref` reads its subject and body.
    func tags(under prefix: String) -> [GitTag] {
        let tags = references(matching: "refs/tags/\(prefix)*").compactMap { name -> GitTag? in
            guard var id = resolve(name) else { return nil }
            var object: OpaquePointer?
            guard git_object_lookup(&object, pointer, &id, GIT_OBJECT_ANY) == 0, let object else { return nil }
            defer { git_object_free(object) }
            let short = String(name.dropFirst("refs/tags/".count))
            var commit: OpaquePointer?
            guard git_object_peel(&commit, object, GIT_OBJECT_COMMIT) == 0, let commit else { return nil }
            defer { git_object_free(commit) }
            guard let commitID = git_object_id(commit)?.pointee else { return nil }
            if git_object_type(object) == GIT_OBJECT_TAG {
                let tagger = git_tag_tagger(object)
                let date = tagger.map { Date(timeIntervalSince1970: TimeInterval($0.pointee.when.time)) }
                    ?? Date(timeIntervalSince1970: TimeInterval(git_commit_time(commit)))
                var message = git_tag_message(object).map { String(cString: $0) } ?? ""
                if let signature = message.range(of: "\n-----BEGIN ") { message = String(message[..<signature.lowerBound]) }
                return GitTag(name: short, commit: commitID.hex, date: date, message: message.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let message = git_commit_message(commit).map { String(cString: $0) } ?? ""
            return GitTag(name: short, commit: commitID.hex, date: Date(timeIntervalSince1970: TimeInterval(git_commit_time(commit))),
                          message: message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return tags.sorted { ($0.date, $1.name) > ($1.date, $0.name) }
    }

    /// An annotated tag on `revision`'s commit, by `author`, signed if the writer signs their
    /// versions: as git does it, with the signature after the message. The message is tidied as `git tag`
    /// tidies it (no trailing spaces, no lines starting with #).
    func createTag(_ name: String, at revision: String, message: String, author: Author) throws {
        guard var id = find("\(revision)^{commit}") else { throw LibGit2Error(code: -1, operation: "tag", message: "„\(revision)“ gibt es nicht") }
        var target: OpaquePointer?
        try LibGit2.check(git_object_lookup(&target, pointer, &id, GIT_OBJECT_COMMIT), "tag")
        defer { git_object_free(target) }
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        try LibGit2.check(git_message_prettify(&buffer, message, 1, CChar(UInt8(ascii: "#"))), "tag")
        let tidy = buffer.ptr.map { String(cString: $0) } ?? message
        var signature: UnsafeMutablePointer<git_signature>?
        try LibGit2.check(git_signature_now(&signature, author.name, author.email), "tag")
        defer { git_signature_free(signature) }
        var tagID = git_oid()
        if DeviceSigning.current != nil, let by = signature?.pointee {
            // Names as libgit2 has tidied them; nothing in a tag's name or an ID can break a line.
            let minutes = Int(abs(by.when.offset))
            let zone = String(format: "%@%02d%02d", by.when.offset < 0 ? "-" : "+", minutes / 60, minutes % 60)
            let content = """
            object \(id.hex)
            type commit
            tag \(name)
            tagger \(String(cString: by.name)) <\(String(cString: by.email))> \(by.when.time) \(zone)

            \(tidy)
            """
            if let own = DeviceSigning.signature(for: Data(content.utf8)) {
                try LibGit2.check(git_tag_create_from_buffer(&tagID, pointer, content + own, 0), "tag")
                return
            }
        }
        try LibGit2.check(git_tag_create(&tagID, pointer, name, target, signature, tidy, 0), "tag")
    }

    // MARK: Signatures and notes

    /// A version's signature as text, what it's for, and when the version was made; nil if it
    /// isn't signed.
    func signature(of commit: git_oid) -> (signature: String, payload: Data, date: Date)? {
        var id = commit
        var signature = git_buf(), payload = git_buf()
        defer {
            git_buf_dispose(&signature)
            git_buf_dispose(&payload)
        }
        guard git_commit_extract_signature(&signature, &payload, pointer, &id, nil) == 0, let text = signature.ptr, let content = payload.ptr else { return nil }
        var object: OpaquePointer?
        guard git_commit_lookup(&object, pointer, &id) == 0 else { return nil }
        defer { git_commit_free(object) }
        return (String(cString: text), Data(bytes: content, count: payload.size), Date(timeIntervalSince1970: TimeInterval(git_commit_time(object))))
    }

    /// The notes under `ref`, by the commit they're on.
    func notes(in ref: String) throws -> [String: String] {
        var iterator: OpaquePointer?
        let code = git_note_iterator_new(&iterator, pointer, ref)
        if code == GIT_ENOTFOUND.rawValue { return [:] }
        try LibGit2.check(code, "notes")
        defer { git_note_iterator_free(iterator) }
        var notes: [String: String] = [:]
        var note = git_oid(), commit = git_oid()
        while git_note_next(&note, &commit, iterator) == 0 {
            if let data = blob(note) { notes[commit.hex] = String(decoding: data, as: UTF8.self) }
        }
        return notes
    }

    /// Replaces the note on `commit` under `ref`.
    func setNote(_ text: String, on commit: git_oid, in ref: String, author: Author) throws {
        var commit = commit, id = git_oid()
        var signature: UnsafeMutablePointer<git_signature>?
        try LibGit2.check(git_signature_now(&signature, author.name, author.email), "notes")
        defer { git_signature_free(signature) }
        try LibGit2.check(git_note_create(&id, pointer, ref, signature, signature, &commit, text, 1), "notes")
    }

    /// Brings `other`'s notes into `ref`, as `git notes merge --strategy=cat_sort_uniq`: where
    /// both have a note on a commit, the lines of both, sorted, each once.
    func mergeNotes(_ other: String, into ref: String, author: Author) throws {
        guard let ours = resolve(ref), let theirs = resolve(other) else { return }
        if isAncestor(theirs, of: ours) { return }
        if isAncestor(ours, of: theirs) { return try setReference(ref, to: theirs) }
        let mine = try notes(in: ref)
        var signature: UnsafeMutablePointer<git_signature>?
        try LibGit2.check(git_signature_now(&signature, author.name, author.email), "notes")
        defer { git_signature_free(signature) }
        // The notes one by one onto ours, on commits that nothing points to; what they end up
        // as is then the merge of both.
        var tip = ours
        for (commit, text) in try notes(in: other) where mine[commit] != text {
            let lines = Set(((mine[commit] ?? "") + "\n" + text).split(separator: "\n").map { Array($0.utf8) })
            let both = mine[commit] == nil ? text : lines.sorted { $0.lexicographicallyPrecedes($1) }
                .map { String(decoding: $0, as: UTF8.self) + "\n" }.joined()
            if both == mine[commit] { continue }
            var id = git_oid(), note = git_oid(), next = git_oid()
            try LibGit2.check(git_oid_fromstr(&id, commit), "notes")
            var parent: OpaquePointer?
            try LibGit2.check(git_commit_lookup(&parent, pointer, &tip), "notes")
            defer { git_commit_free(parent) }
            try LibGit2.check(git_note_commit_create(&next, &note, pointer, parent, signature, signature, &id, both, 1), "notes")
            tip = next
        }
        guard let tree = find("\(tip.hex)^{tree}") else { return }
        try setReference(ref, to: commit(tree: tree, parents: [ours, theirs], message: "notes: Merged remote-tracking notes", author: author))
    }

    func mergeBase(_ a: git_oid, _ b: git_oid) -> git_oid? {
        var a = a, b = b, base = git_oid()
        return git_merge_base(&base, pointer, &a, &b) == 0 ? base : nil
    }

    /// Merges two versions in memory.
    func merge(_ ours: git_oid, _ theirs: git_oid) throws -> MergedFiles {
        var ours = ours, theirs = theirs
        var ourCommit: OpaquePointer?, theirCommit: OpaquePointer?
        try LibGit2.check(git_commit_lookup(&ourCommit, pointer, &ours), "merge")
        defer { git_commit_free(ourCommit) }
        try LibGit2.check(git_commit_lookup(&theirCommit, pointer, &theirs), "merge")
        defer { git_commit_free(theirCommit) }
        var options = git_merge_options()
        git_merge_options_init(&options, UInt32(GIT_MERGE_OPTIONS_VERSION))
        var index: OpaquePointer?
        try LibGit2.check(git_merge_commits(&index, pointer, ourCommit, theirCommit, &options), "merge")
        return MergedFiles(index: index!, repository: self)
    }

    /// Line (= paragraph) based three-way merge of two texts, with git's markers where they
    /// collide. `likeMergeFile`: as `git merge-file` does it, which counts as one collision what
    /// has no word in between; otherwise as `git merge`.
    static func mergeTexts(base: String, ours: String, theirs: String, likeMergeFile: Bool) throws -> (text: String, clean: Bool) {
        func withInput<T>(_ text: String, _ body: (UnsafePointer<git_merge_file_input>) throws -> T) rethrows -> T {
            try text.utf8CString.withUnsafeBufferPointer { buffer in
                var input = git_merge_file_input()
                git_merge_file_input_init(&input, UInt32(GIT_MERGE_FILE_INPUT_VERSION))
                input.ptr = buffer.baseAddress
                input.size = buffer.count - 1  // without the closing NUL
                return try body(&input)
            }
        }
        var options = git_merge_file_options()
        git_merge_file_options_init(&options, UInt32(GIT_MERGE_FILE_OPTIONS_VERSION))
        options.flags = likeMergeFile ? GIT_MERGE_FILE_SIMPLIFY_ALNUM.rawValue : 0
        var result = git_merge_file_result()
        defer { git_merge_file_result_free(&result) }
        try withInput(base) { base in
            try withInput(ours) { ours in
                try withInput(theirs) { theirs in
                    try LibGit2.check(git_merge_file(&result, base, ours, theirs, &options), "merge-file")
                }
            }
        }
        let bytes = result.ptr.map { UnsafeRawBufferPointer(start: $0, count: result.len) }
        return (bytes.map { String(decoding: $0, as: UTF8.self) } ?? "", result.automergeable != 0)
    }

    /// Makes `files` the book's next version, with both versions as parents.
    func commitMerge(_ files: MergedFiles, of ours: git_oid, and theirs: git_oid, message: String, author: Author) throws -> String {
        var treeID = git_oid()
        try LibGit2.check(git_index_write_tree_to(&treeID, files.index, pointer), "merge")
        let commit = try self.commit(tree: treeID, parents: [ours, theirs], message: message, author: author, signed: true)
        try moveForward(to: commit, note: "Zadur: " + (message.components(separatedBy: "\n").first ?? "zusammengeführt"))
        return commit.hex
    }

    fileprivate func store(_ data: Data) throws -> git_oid {
        var id = git_oid()
        try data.withUnsafeBytes { try LibGit2.check(git_blob_create_from_buffer(&id, pointer, $0.baseAddress, $0.count), "merge") }
        return id
    }

    /// Sends `refspecs`; refused references (e.g. not a fast-forward) are an error, refused
    /// snapshots aren't.
    func push(_ refspecs: [String], context: RemoteContext) throws {
        var remote: OpaquePointer?
        try LibGit2.check(git_remote_lookup(&remote, pointer, Self.remoteName), "push")
        defer { git_remote_free(remote) }
        var options = git_push_options()
        git_push_options_init(&options, UInt32(GIT_PUSH_OPTIONS_VERSION))
        context.address = (git_remote_pushurl(remote) ?? git_remote_url(remote)).map { String(cString: $0) }
        context.install(&options.callbacks)
        let code = withStrArray(refspecs) { git_remote_push(remote, $0, &options) }
        try context.check(code, "push")
        // A server that refuses snapshots keeps nothing from them; they stay on the device (as on
        // the Mac). A milestone of the same name set elsewhere first stays there and here.
        let rejected = context.rejectedRefs.filter { !$0.hasPrefix("refs/crea/") && !$0.hasPrefix("refs/tags/") }
        if !rejected.isEmpty {
            throw LibGit2Error(code: -1, operation: "push", message: "abgelehnt: " + rejected.joined(separator: ", "))
        }
    }
}

/// The files of a merge that is no version yet: an index in memory. The book's folder doesn't
/// know of it until `GitRepository.commitMerge`.
final class MergedFiles {
    /// One version of a file.
    struct Side {
        let id: git_oid
        let mode: UInt32
    }

    /// A file both versions changed in ways git can't bring together (nil: deleted, or not there yet).
    struct Conflict {
        let path: String
        let base: Side?, ours: Side?, theirs: Side?
    }

    fileprivate let index: OpaquePointer
    private let repository: GitRepository

    fileprivate init(index: OpaquePointer, repository: GitRepository) {
        self.index = index
        self.repository = repository
    }

    deinit { git_index_free(index) }

    func conflicts() throws -> [Conflict] {
        var iterator: OpaquePointer?
        try LibGit2.check(git_index_conflict_iterator_new(&iterator, index), "merge")
        defer { git_index_conflict_iterator_free(iterator) }
        var conflicts: [Conflict] = []
        var base: UnsafePointer<git_index_entry>?, ours: UnsafePointer<git_index_entry>?, theirs: UnsafePointer<git_index_entry>?
        func side(_ entry: UnsafePointer<git_index_entry>?) -> Side? { entry.map { Side(id: $0.pointee.id, mode: $0.pointee.mode) } }
        while git_index_conflict_next(&base, &ours, &theirs, iterator) == 0 {
            guard let path = (ours ?? theirs ?? base)?.pointee.path else { continue }
            conflicts.append(Conflict(path: String(cString: path), base: side(base), ours: side(ours), theirs: side(theirs)))
        }
        return conflicts
    }

    func contents(_ path: String) -> Data? {
        git_index_get_bypath(index, path, 0).flatMap { repository.blob($0.pointee.id) }
    }

    func contains(_ path: String) -> Bool { git_index_get_bypath(index, path, 0) != nil }

    /// Settles a file (a conflict in it is over).
    func put(_ side: Side, at path: String) throws {
        try remove(path)
        var entry = git_index_entry()
        entry.id = side.id
        entry.mode = side.mode
        try path.withCString {
            entry.path = $0
            try LibGit2.check(git_index_add(index, &entry), "merge")
        }
    }

    func put(_ data: Data, at path: String, mode: UInt32 = UInt32(GIT_FILEMODE_BLOB.rawValue)) throws {
        try put(Side(id: repository.store(data), mode: mode), at: path)
    }

    func remove(_ path: String) throws {
        for code in [git_index_conflict_remove(index, path), git_index_remove(index, path, 0)] where code != GIT_ENOTFOUND.rawValue {
            try LibGit2.check(code, "merge")
        }
    }
}
