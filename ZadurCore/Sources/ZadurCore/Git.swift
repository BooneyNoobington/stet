import Foundation

public struct GitError: Error, LocalizedError {
    public let arguments: [String]
    public let status: Int32
    public let stderr: String

    public var errorDescription: String? {
        "git \(arguments.first ?? "") fehlgeschlagen (\(status)): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

/// Thin wrapper around the system `git`.
///
/// Every call is isolated from the user's own git setup where it would change behaviour
/// (hooks, autocrlf, signing, rebase-on-pull …) and only machine-readable output is parsed.
public final class Git {
    public static var executable = URL(fileURLWithPath: "/usr/bin/git")

    static let isolation = [
        "-c", "core.hooksPath=/dev/null",
        "-c", "core.quotePath=false",
        "-c", "core.autocrlf=false",
        "-c", "core.precomposeunicode=true",
        "-c", "core.fsmonitor=false",
        "-c", "protocol.ext.allow=never",
        "-c", "log.showSignature=false",
        // Repositories nested in a book are never looked into (they'd bring settings of their own).
        "-c", "diff.ignoreSubmodules=all",
        "-c", "submodule.recurse=false",
        "-c", "fetch.recurseSubmodules=false",
        "-c", "commit.gpgsign=false",
        "-c", "tag.gpgsign=false",
        "-c", "pull.rebase=false",
        "-c", "init.defaultBranch=main",
        "-c", "advice.detachedHead=false",
        "-c", "color.ui=false",
    ]

    public let directory: URL

    /// For a book: git uses exactly its `.git`, so a book without one can't end up in the
    /// repository of a folder around it (e.g. a writing folder under git), and its settings are
    /// checked first (see RepositoryGuard).
    public let isRepositoryRoot: Bool

    public init(directory: URL, isRepositoryRoot: Bool = false) {
        self.isRepositoryRoot = isRepositoryRoot
        self.directory = directory
    }

    public struct Output {
        public let status: Int32
        public let data: Data
        public let stderr: String
        public var string: String { String(decoding: data, as: UTF8.self) }
    }

    /// Runs git with `arguments` in `directory`. Throws on a non-zero exit unless it is in `allowedStatus`.
    ///
    /// A call that signs (see `identityArguments`) and fails because of the signature is run
    /// again unsigned, so a locked agent or a missing key never costs a version;
    /// `Signing.onFailure` hears about it.
    @discardableResult
    public func run(
        _ arguments: [String],
        input: Data? = nil,
        environment: [String: String] = [:],
        allowedStatus: Set<Int32> = [0],
        retryUnsigned: Bool = true
    ) async throws -> Output {
        let signs = arguments.contains(Signing.marker)
        var environment = environment
        if signs, let signing = Signing.current?.environment {
            environment.merge(signing) { explicit, _ in explicit }
        }
        do {
            return try await runOnce(arguments, input: input, environment: environment, allowedStatus: allowedStatus)
        } catch let error as GitError where signs && retryUnsigned {
            // If it works without the signature, the signature was the problem.
            guard let output = try? await runOnce(Signing.unsigned(arguments), input: input, environment: environment, allowedStatus: allowedStatus)
            else { throw error }
            Signing.onFailure?(Signing.explain(error.stderr))
            return output
        }
    }

    private func runOnce(
        _ arguments: [String],
        input: Data?,
        environment: [String: String],
        allowedStatus: Set<Int32>
    ) async throws -> Output {
        let directory = directory
        let ceiling = isRepositoryRoot ? directory.deletingLastPathComponent().path : nil
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                if self.isRepositoryRoot {
                    do {
                        try RepositoryGuard.secure(directory)
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                }
                let process = Process()
                process.executableURL = Git.executable
                process.arguments = Git.isolation + arguments
                process.currentDirectoryURL = directory
                var env = ProcessInfo.processInfo.environment
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["LC_MESSAGES"] = "C"
                env["GIT_PAGER"] = "cat"
                if let ceiling {
                    env["GIT_CEILING_DIRECTORIES"] = ceiling
                    env["GIT_DIR"] = directory.appendingPathComponent(".git").path
                    env["GIT_WORK_TREE"] = directory.path
                }
                env.merge(environment) { _, new in new }
                process.environment = env

                let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
                process.standardInput = stdin
                process.standardOutput = stdout
                process.standardError = stderr

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                if let input { stdin.fileHandleForWriting.write(input) }
                try? stdin.fileHandleForWriting.close()

                let out = Buffer(), err = Buffer()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    out.data = stdout.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global().async {
                    err.data = stderr.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                process.waitUntilExit()
                group.wait()

                let output = Output(
                    status: process.terminationStatus,
                    data: out.data,
                    stderr: String(decoding: err.data, as: UTF8.self)
                )
                if allowedStatus.contains(output.status) {
                    continuation.resume(returning: output)
                } else {
                    continuation.resume(throwing: GitError(arguments: arguments, status: output.status, stderr: output.stderr))
                }
            }
        }
    }

    private final class Buffer {
        var data = Data()
    }

    // MARK: Basics

    public func initRepository() async throws {
        try await run(["init", "--quiet", "--initial-branch=main"])
    }

    public func headCommit() async -> String? {
        guard let output = try? await run(["rev-parse", "--verify", "--quiet", "HEAD"], allowedStatus: [0, 1]),
              output.status == 0
        else { return nil }
        return output.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func currentBranch() async -> String? {
        let output = try? await run(["symbolic-ref", "--quiet", "--short", "HEAD"], allowedStatus: [0, 1])
        let name = output?.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    /// Changed paths in the working tree compared with HEAD (including untracked files).
    public func changedPaths() async throws -> [String] {
        let output = try await run(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=all"])
        var paths: [String] = []
        var records = output.string.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let record = records.next() {
            switch record.first {
            case "1":
                paths.append(String(record.split(separator: " ", maxSplits: 8)[8]))
            case "2":
                paths.append(String(record.split(separator: " ", maxSplits: 9)[9]))
                if let original = records.next() { paths.append(String(original)) }
            case "u":
                paths.append(String(record.split(separator: " ", maxSplits: 10)[10]))
            case "?":
                paths.append(String(record.dropFirst(2)))
            default:
                continue
            }
        }
        return paths
    }

    /// Who makes a version: a fallback identity when the user has no git name/email configured,
    /// and (unless `sign` is false, e.g. for snapshots) this Mac's signing setup.
    public func identityArguments(fallbackName: String, sign: Bool = true) async -> [String] {
        let name = try? await run(["config", "user.name"], allowedStatus: [0, 1])
        let email = try? await run(["config", "user.email"], allowedStatus: [0, 1])
        var args: [String] = []
        if name?.status != 0 || name?.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            args += ["-c", "user.name=\(fallbackName)"]
        }
        if email?.status != 0 || email?.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            args += ["-c", "user.email=zadur@localhost"]
        }
        if sign, let signing = Signing.current { args += signing.gitArguments }
        return args
    }

    /// Stages everything and commits. Returns the new commit hash.
    public func commitAll(message: String, identity: [String] = []) async throws -> String {
        try await run(["add", "--all"])
        try await run(identity + ["commit", "--quiet", "--file=-"], input: Data(message.utf8))
        return await headCommit() ?? ""
    }

    public func addNote(_ text: String, to commit: String) async throws {
        try await run(["notes", "add", "--force", "--file=-", commit], input: Data(text.utf8))
    }

    /// Contents of `path` at `revision`, or nil if it doesn't exist there.
    public func show(_ path: String, at revision: String) async -> Data? {
        guard let output = try? await run(["show", "\(revision):\(path)"], allowedStatus: [0, 128]),
              output.status == 0
        else { return nil }
        return output.data
    }

    /// Contents of blobs by object id (one `cat-file --batch` for all of them).
    public func blobs(_ ids: [String]) async throws -> [String: Data] {
        guard !ids.isEmpty else { return [:] }
        let output = try await run(["cat-file", "--batch"], input: Data((ids.joined(separator: "\n") + "\n").utf8))
        let bytes = [UInt8](output.data)
        var result: [String: Data] = [:]
        var index = 0
        while index < bytes.count {
            guard let newline = bytes[index...].firstIndex(of: 0x0a) else { break }
            let header = String(decoding: bytes[index..<newline], as: UTF8.self).split(separator: " ")
            index = newline + 1
            guard header.count == 3, let size = Int(header[2]), index + size <= bytes.count else { continue }
            result[String(header[0])] = Data(bytes[index..<(index + size)])
            index += size + 1
        }
        return result
    }

    public func refs(matching pattern: String) async -> [String] {
        let output = try? await run(["for-each-ref", "--format=%(refname)", pattern])
        return output?.string.split(separator: "\n").map(String.init) ?? []
    }

    public func resolve(_ ref: String) async -> String? {
        guard let output = try? await run(["rev-parse", "--verify", "--quiet", ref], allowedStatus: [0, 1]),
              output.status == 0
        else { return nil }
        return output.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Log

    /// A version as both apps read it (ZadurKit).
    public typealias Commit = GitCommit

    /// History of `revision` (optionally limited to one path, following renames).
    public func log(_ revision: String = "HEAD", path: String? = nil, follow: Bool = true, limit: Int? = nil) async throws -> [Commit] {
        try await log(revisions: [revision], path: path, follow: follow, limit: limit)
    }

    /// History of several revisions together (`git log a b ^c`).
    func log(revisions: [String], path: String? = nil, follow: Bool = true, limit: Int? = nil) async throws -> [Commit] {
        guard !revisions.isEmpty else { return [] }  // git log would take HEAD
        var args = ["log", "--format=%x1e%H%x1f%P%x1f%aI%x1f%an%x1f%ae%x1f%s%x1f%b%x1f%N%x1f"]
        if let limit { args.append("--max-count=\(limit)") }
        if path != nil {
            args.append("--name-only")
            if follow { args.append("--follow") }
        }
        args += revisions
        if let path { args += ["--", path] } else { args.append("--") }

        let output = try await run(args, allowedStatus: [0, 128])
        guard output.status == 0 else { return [] }  // e.g. no commits yet
        let formatter = ISO8601DateFormatter()
        return output.string.split(separator: "\u{1e}").compactMap { record in
            let fields = record.split(separator: "\u{1f}", omittingEmptySubsequences: false)
            guard fields.count >= 9 else { return nil }
            let note = fields[7].trimmingCharacters(in: .whitespacesAndNewlines)
            let pathLine = fields[8].split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return Commit(
                hash: String(fields[0]),
                parents: fields[1].split(separator: " ").map(String.init),
                date: formatter.date(from: String(fields[2])) ?? .distantPast,
                author: String(fields[3]),
                email: String(fields[4]),
                subject: String(fields[5]),
                body: fields[6].trimmingCharacters(in: .whitespacesAndNewlines),
                note: note.isEmpty ? nil : note,
                path: pathLine.map(String.init)
            )
        }
    }

    // MARK: Integrity

    /// nil when the repository is intact, otherwise git's complaint.
    public func integrityProblem() async -> String? {
        guard await headCommit() != nil else { return nil }
        do {
            // Without checking the commit-graph and multi-pack-index files (optional speed-ups):
            // fsck hands their checks the book's path as an argument, git composes it (ä as one
            // character), while GIT_DIR keeps the decomposed form macOS passes on to programs
            // (a + ¨, whatever Zadur sends). The two don't match, and fsck called every book with
            // an umlaut in its path damaged. The history itself is still checked in full.
            let output = try await run(["-c", "core.commitGraph=false", "-c", "core.multiPackIndex=false",
                                        "fsck", "--connectivity-only", "--no-progress", "--no-dangling"], allowedStatus: [0, 1, 2])
            let message = (output.stderr + output.string).trimmingCharacters(in: .whitespacesAndNewlines)
            return output.status == 0 ? nil : (message.isEmpty ? "git fsck meldet Fehler" : message)
        } catch {
            return error.localizedDescription
        }
    }
}

// MARK: - ZadurKit's GitEngine

/// The Mac's git for what ZadurKit does with versions (`BookVersions`): the git program.
extension Git: GitEngine {
    public func log(from revisions: [String], hiding: String?, path: String?, followRenames: Bool, limit: Int?) async throws -> [GitCommit] {
        // Only what exists: git refuses the whole log for one unknown revision.
        var known: [String] = []
        for revision in revisions where await resolve(revision) != nil { known.append(revision) }
        guard !known.isEmpty else { return [] }
        var hidden: [String] = []
        if let hiding, await resolve(hiding) != nil { hidden = ["^" + hiding] }
        return try await log(revisions: known + hidden, path: path, follow: followRenames && known.count == 1, limit: limit)
    }

    public func references(under prefix: String) async -> [String] {
        let pattern = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return await refs(matching: pattern).filter { $0.hasPrefix(prefix) }.sorted()
    }

    public func files(at revision: String) async throws -> [String: String] {
        let listing = try await run(["ls-tree", "-r", "-z", "--full-tree", revision]).string
        var files: [String: String] = [:]
        for record in listing.split(separator: "\0") {
            guard let tab = record.firstIndex(of: "\t") else { continue }
            let meta = record[..<tab].split(separator: " ")
            guard meta.count == 3, meta[1] == "blob" else { continue }
            files[String(record[record.index(after: tab)...])] = String(meta[2])
        }
        return files
    }

    public func isAncestor(_ ancestor: String, of commit: String) async -> Bool {
        (try? await run(["merge-base", "--is-ancestor", ancestor, commit], allowedStatus: [0, 1]))?.status == 0
    }

    /// With an index of its own (`GIT_INDEX_FILE`): `read-tree HEAD`, `add --all`, `write-tree`.
    public func workingTree() async throws -> String {
        let index = FileManager.default.temporaryDirectory.appendingPathComponent("zadur-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        let env = ["GIT_INDEX_FILE": index.path]
        if await headCommit() != nil { try await run(["read-tree", "HEAD"], environment: env) }
        try await run(["add", "--all"], environment: env)
        return try await run(["write-tree"], environment: env).string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func commit(tree: String, parents: [String], message: String, fallbackName: String) async throws -> String {
        let identity = await identityArguments(fallbackName: fallbackName, sign: false)
        return try await run(identity + ["commit-tree", tree] + parents.flatMap { ["-p", $0] } + ["-F", "-"], input: Data(message.utf8))
            .string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func setReference(_ name: String, to commit: String) async throws {
        try await run(["update-ref", name, commit])
    }

    // MARK: Branches and tags

    public func aheadBehind(_ revision: String, _ other: String) async -> (ahead: Int, behind: Int)? {
        guard let output = try? await run(["rev-list", "--left-right", "--count", "\(revision)...\(other)"], allowedStatus: [0, 128]),
              output.status == 0
        else { return nil }
        let counts = output.string.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        return counts.count == 2 ? (counts[0], counts[1]) : nil
    }

    public func mergeBase(_ revision: String, _ other: String) async -> String? {
        guard let output = try? await run(["merge-base", revision, other], allowedStatus: [0, 1, 128]), output.status == 0 else { return nil }
        let hash = output.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return hash.isEmpty ? nil : hash
    }

    public func branchDescription(_ branch: String) async -> String? {
        guard let output = try? await run(["config", "--get", "branch.\(branch).description"], allowedStatus: [0, 1]), output.status == 0 else { return nil }
        let text = output.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public func setBranchDescription(_ branch: String, to text: String) async throws {
        try await run(["config", "branch.\(branch).description", text])
    }

    public func createBranch(_ name: String, at revision: String) async throws {
        try await run(["branch", "--quiet", name, revision])
    }

    public func renameBranch(_ name: String, to newName: String) async throws {
        try await run(["branch", "--move", name, newName])
    }

    public func switchBranch(to branch: String) async throws {
        try await run(["switch", "--quiet", branch])
    }

    public func fastForward(to commit: String) async throws {
        try await run(["merge", "--ff-only", "--quiet", commit])
    }

    /// Subject and body as git reads them, without a signature.
    public func tags(under prefix: String) async -> [GitTag] {
        guard let output = try? await run([
            "for-each-ref", "--sort=-creatordate",
            "--format=%(refname)%1f%(*objectname)%1f%(objectname)%1f%(creatordate:iso-strict)%1f%(contents:subject)%1f%(contents:body)%1e",
            "refs/tags/" + prefix,
        ]) else { return [] }
        let formatter = ISO8601DateFormatter()
        return output.string.split(separator: "\u{1e}").compactMap { record in
            let fields = record.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6, fields[0].hasPrefix("refs/tags/" + prefix) else { return nil }
            let body = fields[5].trimmingCharacters(in: .whitespacesAndNewlines)
            return GitTag(
                name: String(fields[0].dropFirst("refs/tags/".count)),
                commit: fields[1].isEmpty ? fields[2] : fields[1],
                date: formatter.date(from: fields[3]) ?? .distantPast,
                message: body.isEmpty ? fields[4] : fields[4] + "\n\n" + body
            )
        }
    }

    /// Signed if the writer signs their versions (`identityArguments`).
    public func createTag(_ name: String, at revision: String, message: String, fallbackName: String) async throws {
        let identity = await identityArguments(fallbackName: fallbackName)
        try await run(identity + ["tag", "--annotate", "--file=-", name, revision], input: Data(message.utf8))
    }

    // MARK: Notes

    public func notes(in ref: String) async -> [String: String] {
        guard await resolve(ref) != nil, let list = try? await run(["notes", "--ref=\(ref)", "list"]) else { return [:] }
        let pairs = list.string.split(separator: "\n").compactMap { line -> (note: String, commit: String)? in
            let parts = line.split(separator: " ")
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
        guard let contents = try? await blobs(pairs.map(\.note)) else { return [:] }
        return Dictionary(pairs.compactMap { pair in contents[pair.note].map { (pair.commit, String(decoding: $0, as: UTF8.self)) } },
                          uniquingKeysWith: { first, _ in first })
    }

    public func setNote(_ text: String, on commit: String, in ref: String, fallbackName: String) async throws {
        let identity = await identityArguments(fallbackName: fallbackName, sign: false)
        try await run(identity + ["notes", "--ref=\(ref)", "add", "--force", "--file=-", commit], input: Data(text.utf8))
    }

    public func mergeNotes(_ other: String, into ref: String, fallbackName: String) async throws {
        let identity = await identityArguments(fallbackName: fallbackName, sign: false)
        try await run(identity + ["notes", "--ref=\(ref)", "merge", "--quiet", "--strategy=cat_sort_uniq", other], allowedStatus: [0, 1])
    }
}
