import CryptoKit
import Foundation

/// A server's TLS certificate, as far as a writer has to judge one the device doesn't trust: who
/// made it out, for which names, until when, and its fingerprint.
public struct ServerCertificate: Equatable {
    public let der: Data
    /// Who it's made out to, and by whom (the common name, else the organization).
    public let subject: String
    public let issuer: String
    /// Made out by the one it's made out to: what most private servers come with.
    public let isSelfIssued: Bool
    /// The host names and IP addresses it's for.
    public let names: [String]
    public let validFrom: Date
    public let validUntil: Date
    /// The server's public key with its kind, as the certificate holds it.
    private let key: [UInt8]
    private let addresses: [[UInt8]]

    private enum OID {
        static let commonName = "2.5.4.3"
        static let organization = "2.5.4.10"
        static let alternativeNames = "2.5.29.17"
    }

    /// nil if `der` isn't a certificate.
    public init?(der: Data) {
        guard let fields = try? DER.parse(Array(der)).children().first?.children() else { return nil }
        // version [0] (optional), serial number, algorithm, issuer, validity, subject, key, …
        let body = Array(fields.first?.tag == 0xa0 ? fields.dropFirst() : fields[...])
        guard body.count >= 6, body[0].tag == 0x02, body[2].tag == 0x30, body[4].tag == 0x30, body[5].tag == 0x30,
              let period = try? body[3].children(), period.count == 2,
              let from = Self.time(period[0]), let until = Self.time(period[1])
        else { return nil }
        self.der = der
        issuer = Self.name(body[2])
        subject = Self.name(body[4])
        isSelfIssued = body[2].encoded == body[4].encoded
        validFrom = from
        validUntil = until
        key = body[5].encoded

        var names: [String] = [], addresses: [[UInt8]] = []
        for item in (try? body.first { $0.tag == 0xa3 }?.children().first?.children()) ?? [] {
            guard let parts = try? item.children(), let id = parts.first, DER.oidString(id.content) == OID.alternativeNames,
                  let value = parts.last, value.tag == 0x04, let entries = try? DER.parse(value.content).children()
            else { continue }
            for entry in entries {
                if entry.tag == 0x82 {
                    names.append(Self.plain(String(decoding: entry.content, as: UTF8.self)))
                } else if entry.tag == 0x87, let address = Self.text(ofAddress: entry.content) {
                    names.append(address)
                    addresses.append(entry.content)
                }
            }
        }
        self.names = names
        self.addresses = addresses
    }

    /// SHA-256 over the whole certificate, as openssl, browsers and the Mac's keychain show it:
    /// "AB:CD:…".
    public var fingerprint: String { der.sha256.map { String(format: "%02X", $0) }.joined(separator: ":") }

    /// The server's key alone, as git's `http.pinnedPubkey` takes it.
    public var keyPin: String { "sha256//" + Data(key).sha256.base64EncodedString() }

    /// The same server renewed its certificate: whoever answers with it holds the same key.
    public func hasSameKey(as other: ServerCertificate) -> Bool { key == other.key }

    // MARK: What's wrong with it

    public enum Flaw: Equatable {
        case notYetValid, expired
        /// It's for other names than the one the server was asked for by.
        case otherName
    }

    /// What's wrong with it besides who made it out.
    public func flaws(for host: String, at date: Date = Date()) -> [Flaw] {
        var flaws: [Flaw] = []
        if date < validFrom { flaws.append(.notYetValid) }
        if date > validUntil { flaws.append(.expired) }
        if !isFor(host) { flaws.append(.otherName) }
        return flaws
    }

    func isFor(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if let address = Self.bytes(ofAddress: host) { return addresses.contains(address) }
        return names.contains { name in
            let name = name.lowercased()
            if name == host { return true }
            // A star stands for one part of the name.
            guard name.hasPrefix("*."), let dot = host.firstIndex(of: "."), dot != host.startIndex else { return false }
            return host[dot...] == name.dropFirst()
        }
    }

    // MARK: Reading

    private static func time(_ node: DER.Node) -> Date? {
        switch node.tag {
        case 0x18: return DER.generalizedTime(node.content)
        case 0x17:  // two digits for the year: 1950 to 2049
            guard let year = Int(String(decoding: node.content.prefix(2), as: UTF8.self)) else { return nil }
            return DER.generalizedTime(Array((year < 50 ? "20" : "19").utf8) + node.content)
        default: return nil
        }
    }

    private static func name(_ node: DER.Node) -> String {
        var found: [String: String] = [:], last = ""
        for part in (try? node.children()) ?? [] {
            guard let pair = try? part.children().first?.children(), pair.count == 2 else { continue }
            let value = plain(pair[1].tag == 0x1e ? String(bytes: pair[1].content, encoding: .utf16BigEndian) ?? "" : String(decoding: pair[1].content, as: UTF8.self))
            guard !value.isEmpty else { continue }
            found[DER.oidString(pair[0].content)] = value
            last = value
        }
        return found[OID.commonName] ?? found[OID.organization] ?? last
    }

    /// Anyone can write anything into a certificate: one short line of it is shown.
    private static func plain(_ text: String) -> String {
        let hidden = CharacterSet.controlCharacters.union(.newlines).union(.illegalCharacters)
        let line = String(String.UnicodeScalarView(text.unicodeScalars.filter { !hidden.contains($0) })).trimmingCharacters(in: .whitespaces)
        return line.count > 100 ? line.prefix(100) + "…" : line
    }

    private static func text(ofAddress bytes: [UInt8]) -> String? {
        guard bytes.count == 4 || bytes.count == 16 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(bytes.count == 4 ? AF_INET : AF_INET6, bytes, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(cString: buffer)
    }

    private static func bytes(ofAddress text: String) -> [UInt8]? {
        var short = [UInt8](repeating: 0, count: 4), long = [UInt8](repeating: 0, count: 16)
        if inet_pton(AF_INET, text, &short) == 1 { return short }
        if inet_pton(AF_INET6, text, &long) == 1 { return long }
        return nil
    }
}

/// A server's certificate isn't one this device trusts (made out by the server itself or by an
/// authority of its own, expired, for another name), and the writer hasn't agreed to it.
public struct UntrustedCertificate: Error, LocalizedError, Identifiable, Equatable {
    /// The server used to show another certificate: the one the writer agreed to, or (nil) one
    /// this device trusted by itself.
    public struct Change: Equatable {
        public let before: ServerCertificate?
        public init(before: ServerCertificate?) { self.before = before }
    }

    /// With its port unless it's the usual one, as `ServerCertificates` keeps it.
    public let server: String
    /// Without the port, as the certificate would name it.
    public let host: String
    public let certificate: ServerCertificate
    /// nil: the first time this device meets the server.
    public let change: Change?
    public var id: String { server + certificate.fingerprint }

    public init(server: String, host: String, certificate: ServerCertificate, change: Change?) {
        self.server = server
        self.host = host
        self.certificate = certificate
        self.change = change
    }

    public var errorDescription: String? {
        change == nil
            ? "Das Zertifikat von \(server) ist hier noch nicht bestätigt."
            : "\(server) weist sich mit einem anderen Zertifikat aus als bisher."
    }
}

// MARK: - The ones the writer agreed to

/// How a server has shown who it is so far.
public struct KnownCertificate: Codable, Equatable {
    /// The certificate the writer agreed to; nil if the device trusted the server's by itself (a
    /// public authority's, or one whose authority was installed as a profile).
    public var der: Data?
    public var since: Date

    public init(der: Data?, since: Date = Date()) {
        self.der = der
        self.since = since
    }

    public var certificate: ServerCertificate? { der.flatMap(ServerCertificate.init) }
}

/// By server, with its port unless it's the usual one ("nas.local:3000").
public protocol ServerCertificateStore: AnyObject {
    var known: [String: KnownCertificate] { get }
    func remember(_ certificate: KnownCertificate?, for server: String)
}

public final class MemoryServerCertificates: ServerCertificateStore {
    private let lock = NSLock()
    private var certificates: [String: KnownCertificate] = [:]
    public init() {}

    public var known: [String: KnownCertificate] { lock.withLock { certificates } }
    public func remember(_ certificate: KnownCertificate?, for server: String) { lock.withLock { certificates[server] = certificate } }
}

public final class DefaultsServerCertificates: ServerCertificateStore {
    private let defaults: UserDefaults
    private let lock = NSLock()
    private static let key = "ServerCertificates"
    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var stored: [String: KnownCertificate] {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: KnownCertificate].self, from: $0) } ?? [:]
    }

    public var known: [String: KnownCertificate] { lock.withLock { stored } }

    public func remember(_ certificate: KnownCertificate?, for server: String) {
        lock.withLock {
            var all = stored
            all[server] = certificate
            if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.key) }
        }
    }
}

/// Trust on first use, with the writer's word: a certificate the device doesn't trust counts once
/// the writer has agreed to it, for that server only.
public enum ServerCertificates {
    public static var store: ServerCertificateStore = MemoryServerCertificates()

    public enum Answer: Equatable {
        case fine
        /// Nobody has agreed to it yet.
        case unknown
        /// The server used to show another one: the one agreed to, or (nil) one the device
        /// trusted by itself. A server set up anew, or someone in between, such as the sign-in
        /// page of a hotel's Wi-Fi.
        case changed(from: ServerCertificate?)
    }

    /// The device trusts the server's certificate by itself. Remembered, so that another one
    /// later on doesn't pass for a private server met for the first time.
    public static func trustedByDevice(for server: String) {
        if store.known[server] == nil { store.remember(KnownCertificate(der: nil), for: server) }
    }

    /// Whether `certificate`, which the device doesn't trust, is good enough for `server`.
    public static func check(_ certificate: ServerCertificate, for server: String) -> Answer {
        guard let known = store.known[server] else { return .unknown }
        guard let agreed = known.certificate else { return .changed(from: nil) }
        if agreed.der == certificate.der { return .fine }
        guard agreed.hasSameKey(as: certificate) else { return .changed(from: agreed) }
        store.remember(KnownCertificate(der: certificate.der, since: known.since), for: server)
        return .fine
    }

    public static func agree(to certificate: ServerCertificate, for server: String) {
        store.remember(KnownCertificate(der: certificate.der), for: server)
    }

    /// The writer takes it back: the next time, the server's certificate is asked about again.
    public static func forget(_ server: String) { store.remember(nil, for: server) }

    /// What the writer agreed to, by server.
    public static var agreed: [(server: String, certificate: ServerCertificate, since: Date)] {
        store.known.compactMap { server, known in known.certificate.map { (server, $0, known.since) } }.sorted { $0.server < $1.server }
    }
}
