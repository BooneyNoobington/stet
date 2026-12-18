import CryptoKit
import Foundation
import Security
import XCTest
@testable import ZadurCore
@testable import ZadurKit

/// ZadurKit's own signing and checking, which Zadur mobile uses, against the programs the Mac
/// uses for the same: ssh-keygen, git, openssl and Apple's CMSDecoder. Throwaway keys only.
final class SignatureTests: TempDirTestCase {
    private var savedFolder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        savedFolder = SSHKey.folder
        SSHKey.folder = temp.appendingPathComponent("Keys")
    }

    override func tearDownWithError() throws {
        Signing.current = nil
        SSHKey.folder = savedFolder
        try super.tearDownWithError()
    }

    private let payload = Data("tree 0123\nauthor Lene Test\n\nBearbeitet: „Am Steg“\n".utf8)

    // MARK: SSH

    func testSSHKeygenAcceptsZadurKitsSignatures() throws {
        let signer = SSHSigner(Curve25519.Signing.PrivateKey(), comment: "Zadur – Signatur – iPad")
        try Data((signer.publicKey.line + "\n").utf8).write(to: temp.appendingPathComponent("key.pub"))
        let shown = try Tools.run(Tools.sshKeygen, ["-l", "-f", "key.pub"], in: temp).text
        XCTAssertTrue(shown.contains(signer.publicKey.fingerprint), shown)
        XCTAssertEqual(SSHPublicKey(line: signer.publicKey.line), signer.publicKey)

        try Data("* \(signer.publicKey.key)\n".utf8).write(to: temp.appendingPathComponent("allowed"))
        try Data(signer.sign(payload, namespace: "git").utf8).write(to: temp.appendingPathComponent("s.sig"))
        func verify(_ data: Data, _ namespace: String = "git") throws -> Int32 {
            try Tools.run(Tools.sshKeygen, ["-Y", "verify", "-f", "allowed", "-I", "x", "-n", namespace, "-s", "s.sig"], input: data, in: temp).status
        }
        XCTAssertEqual(try verify(payload), 0)
        XCTAssertNotEqual(try verify(payload + Data("!".utf8)), 0)
        XCTAssertNotEqual(try verify(payload, "file"), 0)
    }

    func testZadurKitChecksEveryKindOfSSHKey() throws {
        try payload.write(to: temp.appendingPathComponent("version"))
        for (type, bits) in [("ed25519", nil), ("ecdsa", "256"), ("ecdsa", "384"), ("ecdsa", "521"), ("rsa", "2048")] {
            let name = type + (bits ?? "")
            let made = try Tools.run(Tools.sshKeygen, ["-q", "-t", type] + (bits.map { ["-b", $0] } ?? []) + ["-N", "", "-C", "Probe", "-f", name], in: temp)
            XCTAssertEqual(made.status, 0, made.errors)
            let key = try XCTUnwrap(SSHPublicKey(line: String(contentsOf: temp.appendingPathComponent(name + ".pub"), encoding: .utf8)))
            XCTAssertEqual(key.comment, "Probe")
            XCTAssertTrue(try Tools.run(Tools.sshKeygen, ["-l", "-f", name + ".pub"], in: temp).text.contains(key.fingerprint), name)

            // Several, as an ECDSA signature's numbers differ in length from one to the next.
            for _ in 0..<(type == "ecdsa" ? 12 : 1) {
                try? FileManager.default.removeItem(at: temp.appendingPathComponent("version.sig"))
                XCTAssertEqual(try Tools.run(Tools.sshKeygen, ["-Y", "sign", "-q", "-n", "git", "-f", name, "version"], in: temp).status, 0, name)
                let text = try String(contentsOf: temp.appendingPathComponent("version.sig"), encoding: .utf8)
                let signature = try XCTUnwrap(SSHSignature(armored: text), name)
                XCTAssertEqual(signature.key.blob, key.blob)
                XCTAssertEqual(signature.verify(payload, namespace: "git"), true, name)
                XCTAssertEqual(signature.verify(payload + Data(" ".utf8), namespace: "git"), false, name)
                XCTAssertEqual(signature.verify(payload, namespace: "file"), false, name)
                XCTAssertEqual(SignatureInfo(armored: text, payload: payload, knownKeys: [key], date: Date()).state, .good)
                XCTAssertEqual(SignatureInfo(armored: text, payload: payload, knownKeys: [], date: Date()).state, .unknownKey)
            }
        }
    }

    func testOddSignaturesAreNoSignatures() {
        XCTAssertNil(SSHPublicKey(line: "ssh-ed25519"))
        XCTAssertNil(SSHPublicKey(line: "ssh-rsa " + SSHPublicKey(Curve25519.Signing.PrivateKey().publicKey).blob.base64EncodedString()))
        let broken = "-----BEGIN SSH SIGNATURE-----\nU1NIU0lH/////w==\n-----END SSH SIGNATURE-----"
        XCTAssertEqual(SignatureInfo(armored: broken, payload: payload, knownKeys: [], date: Date()).state, .bad)
        let backwards = "-----END SSH SIGNATURE-----\n-----BEGIN SSH SIGNATURE-----"
        XCTAssertEqual(SignatureInfo(armored: backwards, payload: payload, knownKeys: [], date: Date()).state, .bad)
        let pgp = "-----BEGIN PGP SIGNATURE-----\n\nabc\n-----END PGP SIGNATURE-----"
        XCTAssertEqual(SignatureInfo(armored: pgp, payload: payload, knownKeys: [], date: Date()).state, .cannotCheck)
        let certificate = "-----BEGIN SIGNED MESSAGE-----\nMIIB\n-----END SIGNED MESSAGE-----"
        XCTAssertEqual(SignatureInfo(armored: certificate, payload: payload, knownKeys: [], date: Date()).state, .bad)
    }

    /// What the Mac signed, read as the iPad reads it: the same verdict as git's.
    func testZadurKitAgreesWithGitAboutAVersion() async throws {
        Signing.current = try Signing.makeZadurKey()
        let book = try await Book.create(at: temp.appendingPathComponent("Buch.crea"), title: "Buch", author: "Test")
        let own = try XCTUnwrap(Signing.current?.sshPublicKey.flatMap { SSHPublicKey(line: $0) })
        let (signature, rest) = try await parts(of: "HEAD", in: book)
        for known in [[own], []] {
            let git = await book.git.signatures(of: ["HEAD"], knownKeys: known)["HEAD"]
            let ours = SignatureInfo(armored: signature, payload: rest, knownKeys: known, date: Date())
            XCTAssertEqual(ours.state, git?.state)
            XCTAssertEqual(ours.state, known.isEmpty ? .unknownKey : .good)
            XCTAssertEqual(ours.key, git?.key)
        }
        var changed = rest
        changed.append(contentsOf: Data("x".utf8))
        XCTAssertEqual(SignatureInfo(armored: signature, payload: changed, knownKeys: [own], date: Date()).state, .bad)
    }

    /// A commit's signature, and the commit without it.
    private func parts(of revision: String, in book: Book) async throws -> (signature: String, payload: Data) {
        let text = try await book.git.run(["cat-file", "commit", revision]).string
        var signature: [String] = [], rest: [String] = []
        var inSignature = false, inHeader = true
        for line in text.components(separatedBy: "\n") {
            if inHeader, line.hasPrefix("gpgsig ") { inSignature = true; signature.append(String(line.dropFirst(7))); continue }
            if inSignature, line.hasPrefix(" ") { signature.append(String(line.dropFirst())); continue }
            inSignature = false
            if line.isEmpty { inHeader = false }
            rest.append(line)
        }
        return (signature.joined(separator: "\n"), Data(rest.joined(separator: "\n").utf8))
    }

    // MARK: S/MIME

    /// Certificates from a throwaway authority: one valid, one expired.
    private func makeCertificates() throws -> SecCertificate {
        let config = """
        [req]
        distinguished_name = dn
        prompt = no
        [dn]
        CN = Probe CA
        [ca]
        basicConstraints = critical,CA:true
        keyUsage = critical,keyCertSign
        subjectKeyIdentifier = hash
        [mail]
        basicConstraints = critical,CA:false
        keyUsage = critical,digitalSignature
        extendedKeyUsage = emailProtection
        subjectAltName = email:erika@example.com
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid
        """
        try Data(config.utf8).write(to: temp.appendingPathComponent("c.cnf"))
        func openssl(_ arguments: [String]) throws {
            let result = try Tools.run(Tools.openssl, arguments, in: temp)
            guard result.status == 0 else { throw TimestampError.invalid("openssl", result.errors) }
        }
        try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-days", "30", "-config", "c.cnf", "-extensions", "ca"])
        for name in ["jetzt", "fremd"] {
            try openssl(["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "\(name).key", "-out", "\(name).csr", "-subj", "/CN=Erika Probe"])
            try openssl(["x509", "-req", "-in", "\(name).csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-out", "\(name).pem",
                         "-days", "10", "-sha256", "-extfile", "c.cnf", "-extensions", "mail"])
        }
        try openssl(["x509", "-in", "ca.pem", "-outform", "DER", "-out", "ca.der"])
        return try XCTUnwrap(SecCertificateCreateWithData(nil, Data(contentsOf: temp.appendingPathComponent("ca.der")) as CFData))
    }

    func testCertificatesOnVersions() throws {
        let ca = try makeCertificates()
        try payload.write(to: temp.appendingPathComponent("version"))
        for options in [[], ["-keyid"]] {  // the signer named by issuer and number, or by its key's ID
            let made = try Tools.run(Tools.openssl, ["cms", "-sign", "-binary", "-in", "version", "-signer", "jetzt.pem", "-inkey", "jetzt.key",
                                                     "-md", "sha256", "-outform", "PEM", "-out", "s.pem"] + options, in: temp)
            XCTAssertEqual(made.status, 0, made.errors)
            let text = try String(contentsOf: temp.appendingPathComponent("s.pem"), encoding: .utf8)
                .replacingOccurrences(of: "BEGIN CMS", with: "BEGIN SIGNED MESSAGE").replacingOccurrences(of: "END CMS", with: "END SIGNED MESSAGE")
            let good = SignatureInfo(armored: text, payload: payload, knownKeys: [], date: Date(), anchors: [ca])
            XCTAssertEqual(good.state, .good)
            XCTAssertEqual(good.signer, "Erika Probe")
            let print = try Tools.run(Tools.openssl, ["x509", "-in", "jetzt.pem", "-noout", "-fingerprint", "-sha1"], in: temp).text
            XCTAssertTrue(print.replacingOccurrences(of: ":", with: "").lowercased().contains(good.key), "named as smimesign names it")
            XCTAssertEqual(SignatureInfo(armored: text, payload: payload, knownKeys: [], date: Date()).state, .unknownKey, "nobody vouches for this authority")
            XCTAssertEqual(SignatureInfo(armored: text, payload: payload + Data("x".utf8), knownKeys: [], date: Date(), anchors: [ca]).state, .bad)
        }
    }

    func testAVersionSignedWithSHA1IsNotVouchedFor() throws {
        let ca = try makeCertificates()
        try payload.write(to: temp.appendingPathComponent("version"))
        _ = try Tools.run(Tools.openssl, ["cms", "-sign", "-binary", "-in", "version", "-signer", "jetzt.pem", "-inkey", "jetzt.key",
                                          "-md", "sha1", "-outform", "PEM", "-out", "s.pem"], in: temp)
        let text = try String(contentsOf: temp.appendingPathComponent("s.pem"), encoding: .utf8)
        XCTAssertEqual(SignatureInfo(armored: text, payload: payload, knownKeys: [], date: Date(), anchors: [ca]).state, .cannotCheck)
    }

    // MARK: Timestamps

    /// How the Mac checked stamps before ZadurKit did: Apple's CMS reader.
    private func appleAccepts(_ token: [UInt8]) -> Bool {
        func decoder(_ detached: Data?) -> CMSDecoder? {
            var decoder: CMSDecoder?
            guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder else { return nil }
            if let detached { CMSDecoderSetDetachedContent(decoder, detached as CFData) }
            guard token.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, token.count) }) == errSecSuccess,
                  CMSDecoderFinalizeMessage(decoder) == errSecSuccess else { return nil }
            return decoder
        }
        guard let envelope = decoder(nil) else { return false }
        var content: CFData?
        CMSDecoderCopyContent(envelope, &content)
        guard let content, let checked = decoder(content as Data) else { return false }
        var status = CMSSignerStatus.unsigned
        CMSDecoderCopySignerStatus(checked, 0, SecPolicyCreateBasicX509(), false, &status, nil, nil)
        return status == .valid
    }

    func testStampsAreCheckedAsApplesReaderDoes() async throws {
        let tsa = try LocalTestTSA(in: temp.appendingPathComponent("TSA"))
        let stamp = try await tsa.client.stamp(Data("Ein Satz.".utf8).sha256, at: TimestampAuthority(name: "Dienst", url: "http://a.test"))
        let token = try XCTUnwrap(RFC3161.parseResponse(stamp.response).token)
        XCTAssertTrue(appleAccepts(token))
        let original = try RFC3161.verifyToken(token, anchors: [tsa.caCertificate])
        XCTAssertTrue(original.trusted)

        // A bit changed anywhere: either refused, or (where no signature covers it, such as the
        // second copy of the certificate in this service's stamps) it still says exactly the same.
        var refused = 0, same = 0, onlyApple = 0
        for at in token.indices {
            var changed = token
            changed[at] ^= 0x01
            guard let ours = try? RFC3161.verifyToken(changed, anchors: [tsa.caCertificate]), ours.trusted else {
                refused += 1
                if appleAccepts(changed) { onlyApple += 1 }
                continue
            }
            same += 1
            XCTAssertEqual(ours.digest, original.digest, "byte \(at)")
            XCTAssertEqual(ours.time, original.time, "byte \(at)")
            XCTAssertEqual(ours.serial, original.serial, "byte \(at)")
            XCTAssertEqual(ours.nonce, original.nonce, "byte \(at)")
            XCTAssertEqual(ours.chain, original.chain, "byte \(at)")
        }
        print("TOKEN \(token.count) bytes: \(refused) refused (\(onlyApple) of them not by Apple's reader), \(same) say the same; \(original.embedded.count) certificates inside")
        XCTAssertGreaterThan(refused, token.count / 2)
    }

    /// Both real services' stamps from a book of one's own: ZADUR_STAMPED_BOOK=<folder>. Only
    /// counts are printed.
    func testStampsOfARealBook() async throws {
        let path = try XCTUnwrapOrSkip(ProcessInfo.processInfo.environment["ZADUR_STAMPED_BOOK"], "set ZADUR_STAMPED_BOOK to check a book's stamps")
        let book = try Book(url: URL(fileURLWithPath: path))
        var count = 0, trusted = 0, apple = 0, matching = 0
        for (commit, records) in await book.stamps() {
            let receipts = [try? await book.receipt(for: commit).digest, try? await book.receipt(for: commit, header: Receipt.legacyHeader).digest]
            for record in records {
                count += 1
                if record.verify()?.trusted == true { trusted += 1 }
                if let token = try? RFC3161.parseResponse(record.response).token, appleAccepts(token) { apple += 1 }
                if record.kind == .file || receipts.contains(record.digest) { matching += 1 }
            }
        }
        print("STAMPS \(count), trusted \(trusted), by Apple's reader \(apple), fitting their version or a file \(matching)")
        XCTAssertEqual(trusted, count)
        XCTAssertEqual(apple, count)
        XCTAssertEqual(matching, count)
    }

    private func XCTUnwrapOrSkip(_ value: String?, _ message: String) throws -> String {
        guard let value else { throw XCTSkip(message) }
        return value
    }

    // MARK: Receipts and the queue

    /// The receipt's lines are in git's order, whatever the engine hands over.
    func testReceiptFollowsGitsOrder() async throws {
        let book = try await Book.create(at: temp.appendingPathComponent("Buch.crea"), title: "Buch", author: "Test")
        for path in ["a.txt", "a/b.txt", "a-b.txt", "Ä.txt", "ä/ö.txt", "Z.txt", "z.txt", "assets/leer", "wiki/Café – Hafen.md"] {
            let file = book.url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path == "assets/leer" ? [] : Array(path.utf8)).write(to: file)
        }
        try await book.saveVersion()
        let listed = try await book.git.run(["ls-tree", "-r", "-z", "--name-only", "--full-tree", "HEAD"]).string.split(separator: "\0").map(String.init)
        let receipt = try await book.receipt(for: "HEAD")
        XCTAssertEqual(receipt.paths.map { Array($0.utf8) }, listed.map { Array($0.utf8) })

        // A proof's files are those bytes.
        let folder = temp.appendingPathComponent("Nachweis")
        _ = try await Proof.writeVersion("HEAD", of: book, stamps: [], signing: nil, versionSignature: nil, to: folder)
        let sums = try Tools.run(URL(fileURLWithPath: "/usr/bin/shasum"), ["-a", "256", "-c", "../Beleg.txt"], in: folder.appendingPathComponent("Buch"))
        XCTAssertEqual(sums.status, 0, sums.errors)
        XCTAssertEqual(sums.text.components(separatedBy: ": OK").count - 1, listed.count)
    }

    /// A version saved while the services are still answering for another one isn't forgotten.
    func testStampsQueuedMeanwhileStay() async throws {
        let tsa = try LocalTestTSA(in: temp.appendingPathComponent("TSA"))
        let book = try await Book.create(at: temp.appendingPathComponent("Buch.crea"), title: "Buch", author: "Test")
        try await book.queueVersionStamp()
        let file = temp.appendingPathComponent("Roman.pdf")
        try Data("%PDF".utf8).write(to: file)
        let slow = TimestampClient(transport: { url, body in
            try await book.queueFileStamp(file)
            return try await tsa.client.transport(url, body)
        }, anchors: [tsa.caCertificate])
        let run = await book.processStamps(authorities: [TimestampAuthority(name: "Dienst", url: "http://a.test")], client: slow)
        XCTAssertEqual(run.stamped, 1)
        XCTAssertEqual(run.pending, 1)
        XCTAssertEqual(book.pendingStamps.map(\.fileName), ["Roman.pdf"])
    }

    func testOnlyNewNotesAreSent() async throws {
        let server = temp.appendingPathComponent("server.git")
        try await git(["init", "--quiet", "--bare", "--initial-branch=main", server.path], in: temp)
        let book = try await Book.create(at: temp.appendingPathComponent("Buch.crea"), title: "Buch", author: "Test")
        try await book.connect(to: server.path, device: "a")
        let head = try await book.git.run(["rev-parse", "HEAD"]).string.trimmingCharacters(in: .whitespacesAndNewlines)
        try await book.git.setNote("eins\n", on: head, in: BookStamps.notesRef, fallbackName: "Test")
        func specs() async -> [String] { await book.versions.pushSpecs(remote: "origin", device: "a", notes: BookVersions.syncedNotes).filter { $0.contains("notes") } }
        let before = await specs()
        XCTAssertEqual(before, ["refs/notes/crea-stamps:refs/notes/crea-stamps"])
        _ = try await book.sync(device: "a")
        _ = try await book.sync(device: "a")
        let after = await specs()
        XCTAssertEqual(after, [])
    }
}
