import Foundation

/// The servers the writer has set up or agreed to on this device. A book from someone else may name
/// a server of theirs (or a folder with hooks of its own): Zadur only connects to one after asking.
public protocol ServerTrustStore: AnyObject {
    func isTrusted(_ address: String) -> Bool
    func trust(_ address: String)
}

public final class MemoryServerTrust: ServerTrustStore {
    private let lock = NSLock()
    private var addresses = Set<String>()
    public init() {}

    public func isTrusted(_ address: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return addresses.contains(address)
    }

    public func trust(_ address: String) {
        lock.lock()
        defer { lock.unlock() }
        addresses.insert(address)
    }
}

public final class DefaultsServerTrust: ServerTrustStore {
    private let defaults: UserDefaults
    private static let key = "TrustedServers"
    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Whether anything was ever recorded (false right after updating from a version without it).
    public var hasRecords: Bool { defaults.object(forKey: Self.key) != nil }

    public func isTrusted(_ address: String) -> Bool { (defaults.stringArray(forKey: Self.key) ?? []).contains(address) }

    public func trust(_ address: String) {
        let known = defaults.stringArray(forKey: Self.key) ?? []
        if !known.contains(address) { defaults.set(known + [address], forKey: Self.key) }
    }

    /// Books opened before this existed: their servers were set up here.
    public func begin(with addresses: [String]) {
        guard !hasRecords else { return }
        defaults.set(Array(Set(addresses)).sorted(), forKey: Self.key)
    }
}

public enum ServerTrust {
    public static var store: ServerTrustStore = MemoryServerTrust()
}
