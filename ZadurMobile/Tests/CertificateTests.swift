import Network
import Security
import XCTest
@testable import ZadurKit
@testable import ZadurMobile

/// Servers whose certificate this device doesn't trust: nothing goes there before the writer has
/// agreed, and another certificate later on is asked about again. Against a server in the test,
/// with keys and certificates made for it.
@MainActor
final class CertificateTests: XCTestCase {
    private var folder: URL!
    private var server: TLSServer!
    private var before = (certificates: ServerCertificates.store, trust: ServerTrust.store)
    private let login = GitCredentials(userName: "lene", password: "geheim")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("certificates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        before = (ServerCertificates.store, ServerTrust.store)
        ServerCertificates.store = MemoryServerCertificates()
        ServerTrust.store = MemoryServerTrust()
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
        TestCertificate.removeAll()
        ServerCertificates.store = before.certificates
        ServerTrust.store = before.trust
        try? FileManager.default.removeItem(at: folder)
    }

    private func start(_ certificate: TestCertificate) async throws {
        server = try await TLSServer(certificate)
    }

    private var address: String { "https://localhost:\(server.port)/buch.git" }
    private var serverName: String { "localhost:\(server.port)" }

    /// Tries to load from the server, and tells how that ended.
    private func load(_ address: String? = nil) -> Error? {
        let place = folder.appendingPathComponent(UUID().uuidString)
        do {
            _ = try GitRepository.clone(from: address ?? self.address, to: place, context: RemoteContext(credentials: login))
            return nil
        } catch { return error }
    }

    func testNothingIsSentBeforeTheWriterAgrees() async throws {
        let certificate = try TestCertificate(names: ["localhost"])
        try await start(certificate)
        let asked = try XCTUnwrap(load() as? UntrustedCertificate)
        XCTAssertEqual(asked.server, serverName)
        XCTAssertEqual(asked.host, "localhost")
        XCTAssertEqual(asked.certificate.der, certificate.der)
        XCTAssertNil(asked.change)
        XCTAssertTrue(asked.certificate.isSelfIssued)
        XCTAssertEqual(asked.certificate.flaws(for: asked.host), [])
        XCTAssertEqual(server.requests, [], "neither a request nor the login")
        XCTAssertNotNil(load() as? UntrustedCertificate, "asking isn't agreeing")

        ServerCertificates.agree(to: asked.certificate, for: asked.server)
        guard case .notFound? = load() as? ServerRefusal else { return XCTFail("the server has no book, and says so") }
        XCTAssertTrue(server.requests.contains { $0.contains("Authorization: Basic") })
    }

    func testAnotherCertificateLaterOn() async throws {
        let first = try TestCertificate(names: ["localhost"])
        try await start(first)
        ServerCertificates.agree(to: try XCTUnwrap(ServerCertificate(der: first.der)), for: serverName)
        XCTAssertNotNil(load() as? ServerRefusal)

        // Renewed, with the same key.
        try await server.restart(with: TestCertificate(names: ["localhost", "nas.local"], key: first.key))
        XCTAssertNotNil(load() as? ServerRefusal)

        // Someone else's.
        try await server.restart(with: TestCertificate(names: ["localhost"]))
        let asked = try XCTUnwrap(load() as? UntrustedCertificate)
        XCTAssertEqual(asked.change?.before?.names, ["localhost", "nas.local"])
        XCTAssertEqual(server.requests, [])
    }

    func testOneTheDeviceTrustedBefore() async throws {
        try await start(TestCertificate(names: ["wlan.hotel.example"]))
        ServerCertificates.trustedByDevice(for: serverName)
        let asked = try XCTUnwrap(load() as? UntrustedCertificate)
        XCTAssertEqual(asked.change, .init(before: nil))
        XCTAssertEqual(asked.certificate.flaws(for: asked.host), [.otherName])
        XCTAssertEqual(server.requests, [])
    }

    /// Expired, and reached by an address it doesn't name: common at home, and the writer's call.
    func testExpiredAndForAnotherName() async throws {
        try await start(TestCertificate(names: ["nas.local"], until: Date(timeIntervalSinceNow: -86400)))
        let address = "https://127.0.0.1:\(server.port)/buch.git"
        let asked = try XCTUnwrap(load(address) as? UntrustedCertificate)
        XCTAssertEqual(asked.server, "127.0.0.1:\(server.port)")
        XCTAssertEqual(asked.certificate.flaws(for: asked.host), [.expired, .otherName])
        ServerCertificates.agree(to: asked.certificate, for: asked.server)
        XCTAssertNotNil(load(address) as? ServerRefusal)
        XCTAssertNotNil(load() as? UntrustedCertificate, "only for the address it was agreed to for")
    }

    /// Syncing by itself asks nothing and sends nothing; "Abgleichen" shows the certificate, and
    /// goes on once the writer has agreed.
    func testTheOpenBook() async throws {
        try await start(TestCertificate(names: ["localhost"]))
        let place = folder.appendingPathComponent("Sommer.crea")
        _ = try MobileBook.create(at: place, title: "Sommer", author: Author(name: "Lene Test", email: "lene@example.com"))
        try GitRepository.open(place).addServer(address)
        ServerTrust.store.trust(address)
        let model = AppModel(), settings = (model.backupSettings.automatic, model.syncsByItself)
        model.backupSettings.automatic = false
        model.syncsByItself = true

        await model.openBook(place)
        await model.quiet.finish()
        guard case .untrustedCertificate = model.serverState else { return XCTFail("\(model.serverState)") }
        XCTAssertEqual(model.serverTaskNote?.text, "Zertifikat prüfen")
        XCTAssertNil(model.untrustedCertificate, "no question unasked")

        await model.sync()
        XCTAssertNotNil(model.untrustedCertificate)
        XCTAssertTrue(model.isProblem)
        // Not now: the line goes on reminding.
        model.untrustedCertificate = nil
        await model.certificateSheetClosed()
        XCTAssertFalse(model.isProblem)
        XCTAssertEqual(model.serverTaskNote?.text, "Zertifikat prüfen")
        XCTAssertEqual(server.requests, [])

        await model.sync()
        model.trustCertificate()
        XCTAssertNil(model.untrustedCertificate)
        await model.certificateSheetClosed()
        XCTAssertFalse(server.requests.isEmpty, "tried again")
        XCTAssertNil(model.untrustedCertificate)
        XCTAssertNotNil(model.loginRequest, "the server wants a login now: \(model.status)")
        XCTAssertEqual(ServerCertificates.agreed.map(\.server), [serverName])

        model.loginRequest = nil
        await model.closeBook()
        await model.quiet.finish()
        (model.backupSettings.automatic, model.syncsByItself) = settings
    }
}

// MARK: - The server

/// A self-signed certificate for a key of its own, made here.
private struct TestCertificate {
    let der: Data
    let key: SecKey
    let identity: sec_identity_t

    private static let label = "zadur-test-certificate"

    init(names: [String], key: SecKey? = nil, until: Date = Date(timeIntervalSinceNow: 30 * 86400)) throws {
        struct Failed: Error { let step: String }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrApplicationTag: Data(Self.label.utf8)] as [CFString: Any],
        ]
        guard let key = key ?? SecKeyCreateRandomKey(attributes as CFDictionary, nil), let shared = SecKeyCopyPublicKey(key),
              let point = SecKeyCopyExternalRepresentation(shared, nil) as Data? else { throw Failed(step: "key") }
        let who = DER.sequence([DER.encode(0x31, DER.sequence([DER.oid("2.5.4.3"), DER.encode(0x0c, Array("Testserver".utf8))]))])
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        let period = [until.addingTimeInterval(-60 * 86400), until].map { DER.encode(0x17, Array(formatter.string(from: $0).utf8)) }
        let algorithm = DER.sequence([DER.oid("1.2.840.10045.4.3.2")])
        let alternatives = DER.sequence(names.map { DER.encode(0x82, Array($0.utf8)) })
        let body = DER.sequence([
            DER.encode(0xa0, DER.integer(2)),
            DER.integer(Array(UUID().uuidString.utf8.prefix(8))),
            algorithm, who, DER.sequence(period), who,
            DER.sequence([DER.sequence([DER.oid("1.2.840.10045.2.1"), DER.oid("1.2.840.10045.3.1.7")]), DER.encode(0x03, [0] + Array(point))]),
            DER.encode(0xa3, DER.sequence([DER.sequence([DER.oid("2.5.29.17"), DER.octetString(alternatives)])])),
        ])
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(body) as CFData, nil) as Data? else { throw Failed(step: "signature") }
        let der = Data(DER.sequence([body, algorithm, DER.encode(0x03, [0] + Array(signature))]))
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { throw Failed(step: "certificate") }

        // iOS pairs the two in the keychain only.
        let added = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: certificate, kSecAttrLabel: Self.label] as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failed(step: "keychain \(added)") }
        var found: CFTypeRef?
        SecItemCopyMatching([kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true] as CFDictionary, &found)
        let pair = (found as? [SecIdentity])?.first {
            var own: SecCertificate?
            SecIdentityCopyCertificate($0, &own)
            return own.map { SecCertificateCopyData($0) as Data } == der
        }
        guard let pair, let identity = sec_identity_create(pair) else { throw Failed(step: "identity") }
        self.der = der
        self.key = key
        self.identity = identity
    }

    static func removeAll() {
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrApplicationTag: Data(label.utf8)] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: label] as CFDictionary)
    }
}

/// Answers every request over HTTPS: it wants a login, and then has no such repository.
private final class TLSServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tls-server")
    private let lock = NSLock()
    private var listener: NWListener!
    private var heads: [String] = []
    private(set) var port: UInt16 = 0

    /// What came in since the server was started: the requests without their bodies.
    var requests: [String] { lock.withLock { heads } }

    init(_ certificate: TestCertificate) async throws { try await start(certificate) }

    func restart(with certificate: TestCertificate) async throws {
        stop()
        lock.withLock { heads = [] }
        // The listener before this one gives its port back in its own time.
        for _ in 0..<50 {
            do { return try await start(certificate) } catch NWError.posix(.EADDRINUSE) { try await Task.sleep(for: .milliseconds(100)) }
        }
        try await start(certificate)
    }

    func stop() { listener.cancel() }

    private func start(_ certificate: TestCertificate) async throws {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(options.securityProtocolOptions, certificate.identity)
        let parameters = NWParameters(tls: options)
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            read(connection, Data())
        }
        let states = AsyncStream<NWListener.State> { states in listener.stateUpdateHandler = { states.yield($0) } }
        listener.start(queue: queue)
        for await state in states {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
        self.listener = listener
        port = listener.port?.rawValue ?? 0
    }

    private func read(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let all = sofar + data
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return isComplete ? connection.cancel() : read(connection, all) }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
            lock.withLock { self.heads.append(head) }
            let answer = head.contains("Authorization: Basic")
                ? "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"
                : "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Test\"\r\nContent-Length: 0\r\n\r\n"
            connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in self.read(connection, Data()) })
        }
    }
}
