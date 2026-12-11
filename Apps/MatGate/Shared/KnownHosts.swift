import Foundation

/// The certificates this device trusts, trust on first use (docs/MATGATE.md › 3): `known-hosts.json` in the app group, `host:port` → the SHA-256 of
/// the certificate (with what it said and when it was trusted). Unknown: the session asks (Vertrauen / Nur diesmal / Abbrechen); changed: a blocking
/// warning. Safe to use from any thread (the sessions check while they connect).
final class KnownHosts: @unchecked Sendable {
    struct Entry: Codable, Hashable, Sendable {
        var sha256: String
        var subject: String
        var trustedAt: Date

        init(sha256: String, subject: String = "", trustedAt: Date = Date()) {
            self.sha256 = sha256
            self.subject = subject
            self.trustedAt = trustedAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sha256 = try c.decode(String.self, forKey: .sha256)
            subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
            trustedAt = try c.decodeIfPresent(Date.self, forKey: .trustedAt) ?? Date(timeIntervalSince1970: 0)
        }
    }

    /// What a certificate is to this device.
    enum Verdict: Equatable, Sendable {
        /// Trusted before with this fingerprint.
        case known
        /// Never seen at this host and port.
        case unknown
        /// Another certificate than the one trusted before (`previous`): a blocking warning.
        case changed(previous: String)
    }

    let file: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    init(folder: URL) {
        file = folder.appendingPathComponent("known-hosts.json")
        entries = (try? Self.decoder.decode([String: Entry].self, from: Data(contentsOf: file))) ?? [:]
    }

    /// `host:port` as the key: the host in lowercase, an IPv6 address in brackets.
    static func key(host: String, port: Int) -> String {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        return (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    }

    /// A fingerprint as it is compared: hex without separators, lowercase.
    static func normalized(_ sha256: String) -> String {
        sha256.lowercased().filter { $0.isHexDigit }
    }

    func verdict(host: String, port: Int, sha256: String) -> Verdict {
        let key = Self.key(host: host, port: port)
        guard let entry = lock.withLock({ entries[key] }) else {
            return .unknown
        }

        return Self.normalized(entry.sha256) == Self.normalized(sha256) ? .known : .changed(previous: entry.sha256)
    }

    func trust(host: String, port: Int, sha256: String, subject: String = "", now: Date = Date()) {
        let key = Self.key(host: host, port: port)
        lock.withLock {
            entries[key] = Entry(sha256: Self.normalized(sha256), subject: subject, trustedAt: now)
        }
        save()
    }

    func forget(_ key: String) {
        _ = lock.withLock { entries.removeValue(forKey: key) }
        save()
    }

    func forgetAll() {
        lock.withLock { entries.removeAll() }
        save()
    }

    /// Every trusted certificate, by host.
    func all() -> [(key: String, entry: Entry)] {
        lock.withLock { entries.map { (key: $0.key, entry: $0.value) } }.sorted { $0.key < $1.key }
    }

    /// The fingerprint in pairs ("AB:CD:…"), as the sheet and the settings show it.
    static func display(_ sha256: String) -> String {
        let hex = normalized(sha256).uppercased()
        var pairs: [String] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            pairs.append(String(hex[index..<next]))
            index = next
        }
        return pairs.joined(separator: ":")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func save() {
        let snapshot = lock.withLock { entries }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Self.encoder.encode(snapshot).write(to: file, options: [.atomic])
    }
}
