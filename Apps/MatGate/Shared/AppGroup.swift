import Foundation
import MatKit

/// Where MatGate keeps what it knows (docs/MATGATE.md › 9): the files in the app group's folder `MatGate/` (library.json, accounts.json,
/// known-hosts.json, matgate/<account>.json), the secrets in the keychain – the passwords of the own connections (`…vault`, account `conn:<uuid>`)
/// and the tokens of the Matgates (`…matgate`, account `<accountId>`), readable after the first unlock and never leaving this device. Never a secret
/// in a file, the defaults, a log or a screenshot.
enum AppGroup {
    static let identifier = "group.info.schmoldt.matgate"
    static let vaultService = "info.schmoldt.matgate.vault"
    static let matgateService = "info.schmoldt.matgate.matgate"

    static var defaults: UserDefaults { UserDefaults(suiteName: identifier) ?? .standard }

    /// The folder `MatGate/` of the group; the app's own Application Support where the group is not granted (a build signed to run locally).
    static var folder: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("MatGate", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static var vaultKeychain: KeychainStore {
        KeychainStore(service: vaultService, accessGroup: identifier, accessible: .afterFirstUnlockThisDeviceOnly)
    }

    static var matgateKeychain: KeychainStore {
        KeychainStore(service: matgateService, accessGroup: identifier, accessible: .afterFirstUnlockThisDeviceOnly)
    }
}

/// Where a secret is kept: the keychain, or (tests, a first start of the screenshots) memory.
protocol SecretStore: Sendable {
    func read(_ account: String) -> String?
    @discardableResult func write(_ value: String, account: String) -> Bool
    func delete(_ account: String)
}

extension KeychainStore: SecretStore {}

/// Secrets in memory only: the unit tests and `MATGATE_RESET` / `MATGATE_DEMO` (nothing of a test run reaches the keychain).
final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    init(_ values: [String: String] = [:]) {
        self.values = values
    }

    func read(_ account: String) -> String? {
        lock.withLock { values[account] }
    }

    @discardableResult
    func write(_ value: String, account: String) -> Bool {
        lock.withLock { values[account] = value }
        return true
    }

    func delete(_ account: String) {
        _ = lock.withLock { values.removeValue(forKey: account) }
    }
}

/// The passwords of the own connections, saved only when the person asks for it ("Im Schlüsselbund speichern"): keychain service
/// `info.schmoldt.matgate.vault`, account `conn:<uuid>`. A password asked for by a Matgate (`screen.auth`) is never kept.
struct Vault: Sendable {
    let secrets: SecretStore

    static func account(_ connectionID: UUID) -> String {
        "conn:" + connectionID.uuidString.lowercased()
    }

    func password(for connectionID: UUID) -> String? {
        secrets.read(Self.account(connectionID))
    }

    func hasPassword(_ connectionID: UUID) -> Bool {
        password(for: connectionID) != nil
    }

    @discardableResult
    func setPassword(_ password: String, for connectionID: UUID) -> Bool {
        secrets.write(password, account: Self.account(connectionID))
    }

    /// The private key of an SSH connection (the text of the file imported; ThixGate's `KeyFile` keeps only its name here), and its passphrase
    /// (only with "Im Schlüsselbund speichern").
    static func keyAccount(_ connectionID: UUID) -> String {
        "key:" + connectionID.uuidString.lowercased()
    }

    static func passphraseAccount(_ connectionID: UUID) -> String {
        "passphrase:" + connectionID.uuidString.lowercased()
    }

    func privateKey(for connectionID: UUID) -> String? {
        secrets.read(Self.keyAccount(connectionID))
    }

    @discardableResult
    func setPrivateKey(_ text: String?, for connectionID: UUID) -> Bool {
        guard let text, !text.isEmpty else {
            secrets.delete(Self.keyAccount(connectionID))
            secrets.delete(Self.passphraseAccount(connectionID))
            return true
        }
        // a new key: the passphrase of the old one is no longer of use
        secrets.delete(Self.passphraseAccount(connectionID))
        return secrets.write(text, account: Self.keyAccount(connectionID))
    }

    func passphrase(for connectionID: UUID) -> String? {
        secrets.read(Self.passphraseAccount(connectionID))
    }

    @discardableResult
    func setPassphrase(_ passphrase: String, for connectionID: UUID) -> Bool {
        secrets.write(passphrase, account: Self.passphraseAccount(connectionID))
    }

    /// Only the password (the key stays).
    func forgetPassword(_ connectionID: UUID) {
        secrets.delete(Self.account(connectionID))
    }

    func forget(_ connectionID: UUID) {
        secrets.delete(Self.keyAccount(connectionID))
        secrets.delete(Self.passphraseAccount(connectionID))
        secrets.delete(Self.account(connectionID))
    }
}
