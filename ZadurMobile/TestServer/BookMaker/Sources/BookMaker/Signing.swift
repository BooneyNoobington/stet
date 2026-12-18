import Foundation
import ZadurCore

// The Mac's half of scripts/test-mobile-signing.sh: a book signed and stamped here, and what the
// Mac's tools say about it after Zadur mobile went on writing, signing and stamping. Throwaway
// keys and a local timestamp authority.

private func run(_ tool: String, _ arguments: [String], in folder: URL, input: URL? = nil) throws -> (status: Int32, text: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.currentDirectoryURL = folder
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = try input.map { try FileHandle(forReadingFrom: $0) } ?? FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

func makeSignedBook(in folder: URL) async throws {
    SSHKey.folder = folder.appendingPathComponent("Keys")
    let setup = try Signing.makeZadurKey()
    Signing.current = setup
    let tsa = try LocalTestTSA(in: folder.appendingPathComponent("TSA"))
    try FileManager.default.copyItem(at: folder.appendingPathComponent("TSA/ca.der"), to: folder.appendingPathComponent("mac-ca.der"))
    let book = try await Book.create(at: folder.appendingPathComponent("Buch.crea"), title: "Ein Sommer am See", author: "Lene Test")
    try book.registerSigner(setup)
    for (index, path) in ["wiki/Café – Hafen.md", "assets/ä.txt", "a-b.txt", "a/b.txt"].enumerated() {
        let file = book.url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Datei \(index)\n".utf8).write(to: file)
        try await book.saveVersion()
    }
    try await book.setMilestone(name: "Vom Mac")
    try await book.queueVersionStamp()
    let services = [TimestampAuthority(name: "Mac-Dienst", url: "http://mac.test")]
    guard await book.processStamps(authorities: services, client: tsa.client).stamped == 1 else { fatalError("no stamp") }
    var receipts: [String: String] = [:]
    for version in try await book.git.log() {
        receipts[version.hash] = try await book.receipt(for: version.hash).digest.map { String(format: "%02x", $0) }.joined()
    }
    try JSONEncoder().encode(receipts).write(to: folder.appendingPathComponent("receipts.json"))
    print("\(receipts.count) versions from the Mac")
}

func checkSignedBook(in folder: URL) async throws {
    var failures = 0
    func check(_ what: String, _ good: Bool, _ detail: String = "") {
        print((good ? "ok     " : "FAILED ") + what + (good ? "" : ": \(detail)"))
        if !good { failures += 1 }
    }
    let book = try Book(url: folder.appendingPathComponent("Buch.crea"))
    let versions = try await book.git.log()
    let signatures = await book.signatures(of: versions.map(\.hash))
    check("git accepts all \(versions.count) versions' signatures", versions.allSatisfy { signatures[$0.hash]?.state == .good },
          versions.map { signatures[$0.hash]?.state.rawValue ?? "?" }.joined(separator: " "))
    check("two keys signed", Set(signatures.values.map(\.key)).count == 2)

    let allowed = folder.appendingPathComponent("allowed")
    try Data(book.signers().map { "* \($0.publicKey)\n" }.joined().utf8).write(to: allowed)
    let tag = try run("/usr/bin/git", ["-c", "gpg.ssh.allowedSignersFile=\(allowed.path)", "tag", "-v", "milestone/Vom-iPad"], in: book.url)
    check("git accepts the milestone's signature", tag.status == 0, tag.text)
    let fsck = try run("/usr/bin/git", ["fsck", "--strict", "--no-dangling"], in: book.url)
    check("git fsck --strict", fsck.status == 0, fsck.text)
    let status = try run("/usr/bin/git", ["status", "--porcelain"], in: book.url)
    check("git sees no changes", status.text.isEmpty, status.text)
    let milestones = await book.milestones().map(\.name).sorted()
    check("the Mac reads both milestones", milestones == ["Vom Mac", "Vom iPad"], "\(milestones)")

    func certificate(_ name: String) throws -> SecCertificate {
        SecCertificateCreateWithData(nil, try Data(contentsOf: folder.appendingPathComponent(name)) as CFData)!
    }
    let stamps = await book.stamps()
    let iPad = try certificate("ipad-ca.der"), mac = try certificate("mac-ca.der")
    var good = 0, all = 0
    for (commit, records) in stamps {
        let digest = try await book.receipt(for: commit).digest
        for record in records {
            all += 1
            if record.digest == digest, record.verify(anchors: [record.authority == "Mac-Dienst" ? mac : iPad])?.trusted == true { good += 1 }
        }
    }
    check("all \(all) stamps are for their versions", good == all && all == 2 * versions.count + 1, "\(good)")

    let proof = folder.appendingPathComponent("Nachweis")
    let sums = try run("/usr/bin/shasum", ["-a", "256", "-c", "../Beleg.txt"], in: proof.appendingPathComponent("Buch"))
    check("shasum accepts the proof's files", sums.status == 0, sums.text)
    let signed = try run("/usr/bin/ssh-keygen", ["-Y", "verify", "-f", "Schlüssel.allowed_signers", "-I", "autor", "-n", "stet-nachweis", "-s", "Beleg.txt.sig"],
                         in: proof, input: proof.appendingPathComponent("Beleg.txt"))
    check("ssh-keygen accepts the proof's signature", signed.status == 0, signed.text)
    _ = try run("/usr/bin/openssl", ["x509", "-inform", "DER", "-in", "ipad-ca.der", "-out", "ipad-ca.pem"], in: folder)
    for service in ["Dienst A", "Dienst B"] {
        var verdicts: [String] = []
        for tool in ["/usr/bin/openssl", "/opt/homebrew/opt/openssl/bin/openssl"] where FileManager.default.isExecutableFile(atPath: tool) {
            verdicts.append(try run(tool, ["ts", "-verify", "-data", "Beleg.txt", "-in", "Zeitstempel – \(service).tsr", "-CAfile", "../ipad-ca.pem",
                                           "-untrusted", "Zertifikate-\(service.replacingOccurrences(of: " ", with: "-")).pem"], in: proof).text)
        }
        check("every openssl (\(verdicts.count)) accepts the stamp of \(service)", verdicts.allSatisfy { $0.contains("Verification: OK") }, verdicts.joined(separator: "\n"))
    }
    if failures > 0 { exit(1) }
}
