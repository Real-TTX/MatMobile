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

    /// `host:port` as the key: the host in lowercase, an IPv6 address in brackets; an SSH host key under `ssh://host:port` (a key is no certificate,
    /// and a server may have both on one address).
    static func key(host: String, port: Int, scheme: String = "") -> String {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        return (scheme.isEmpty ? "" : scheme + "://") + (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    }

    /// A fingerprint as it is compared: hex without separators, lowercase.
    static func normalized(_ sha256: String) -> String {
        sha256.lowercased().filter { $0.isHexDigit }
    }

    /// A SHA-256 fingerprint: 64 hex digits once the separators are gone.
    static func isFingerprint(_ sha256: String) -> Bool {
        let hex = normalized(sha256)
        return hex.count == 64 && sha256.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == " " || $0 == "-" }
    }

    /// What the certificate is to this device. A fingerprint that is not one (empty, cut short, garbage) is never `.known` – an empty one would
    /// otherwise match an entry that normalised to empty.
    func verdict(host: String, port: Int, sha256: String, scheme: String = "") -> Verdict {
        let key = Self.key(host: host, port: port, scheme: scheme)
        guard let entry = lock.withLock({ entries[key] }) else {
            return .unknown
        }

        return Self.isFingerprint(sha256) && Self.normalized(entry.sha256) == Self.normalized(sha256) ? .known : .changed(previous: entry.sha256)
    }

    /// Trusts a certificate at this host and port; false (nothing kept) for a value that is no SHA-256 fingerprint.
    @discardableResult
    func trust(host: String, port: Int, sha256: String, subject: String = "", scheme: String = "", now: Date = Date()) -> Bool {
        guard Self.isFingerprint(sha256) else {
            return false
        }

        let key = Self.key(host: host, port: port, scheme: scheme)
        change { $0[key] = Entry(sha256: Self.normalized(sha256), subject: subject, trustedAt: now) }
        return true
    }

    func forget(_ key: String) {
        change { _ = $0.removeValue(forKey: key) }
    }

    func forgetAll() {
        change { $0.removeAll() }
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

    /// An SSH host key's fingerprint as OpenSSH writes it ("SHA256:" + base64 without padding – what `ssh-keygen -lf` shows on the server).
    static func sshDisplay(_ sha256: String) -> String {
        let hex = normalized(sha256)
        guard hex.count == 64 else { return display(sha256) }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return "SHA256:" + Data(bytes).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// The fingerprint of an entry as it is shown: an SSH host key as OpenSSH writes it, a certificate in hex pairs.
    static func display(key: String, sha256: String) -> String {
        key.hasPrefix("ssh://") ? sshDisplay(sha256) : display(sha256)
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

    /// Changes the entries and writes the file under the same lock: two sessions trusting at once never write an older state last.
    private func change(_ body: (inout [String: Entry]) -> Void) {
        lock.withLock {
            body(&entries)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Self.encoder.encode(entries).write(to: file, options: [.atomic])
        }
    }
}
