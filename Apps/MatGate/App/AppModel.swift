import Foundation
import MatKit
import Observation
import UIKit

/// The library, the Matgate accounts with the copies of their libraries, the trusted certificates and the sessions – one for the app, shared by every
/// window. Every change goes through the stores (`LibraryStore`, `MatgateAccounts`), then into what the views show.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel.live()

    let library: LibraryStore
    let accountStore: MatgateAccounts
    let knownHosts: KnownHosts
    let vault: Vault
    let sessions = SessionManager()
    /// Files and secrets of a test run that are thrown away (`MATGATE_RESET`, `MATGATE_DEMO`): nothing is kept in the defaults.
    let temporary: Bool

    private(set) var data = LibraryData()
    private(set) var accounts: [MatgateAccount] = []
    private(set) var matgateLibraries: [UUID: MatgateLibrary] = [:]
    /// The Matgates whose library is being read.
    private(set) var refreshing: Set<UUID> = []
    /// Why the library of a Matgate could not be read (shown in its section and its page).
    private(set) var problems: [UUID: String] = [:]
    /// The first start is over ("Auf diesem Gerät loslegen", or a Matgate signed in).
    private(set) var started: Bool
    /// A message for the person (a Matgate signed this device out).
    var notice: String?

    private var lastRefresh: Date?
    private var loop: Task<Void, Never>?

    init(folder: URL, accountSecrets: SecretStore, vaultSecrets: SecretStore, temporary: Bool, started: Bool? = nil) {
        library = LibraryStore(folder: folder)
        accountStore = MatgateAccounts(folder: folder, secrets: accountSecrets)
        knownHosts = KnownHosts(folder: folder)
        vault = Vault(secrets: vaultSecrets)
        self.temporary = temporary
        self.started = started ?? AppGroup.defaults.bool(forKey: "started")
        sessions.context = SessionContext.live(self)
    }

    var tree: LibraryTree {
        LibraryTree(library: data, accounts: accounts, matgate: matgateLibraries)
    }

    func tree(search: String) -> LibraryTree {
        LibraryTree(library: data, accounts: accounts, matgate: matgateLibraries, search: search)
    }

    /// What the stores have, into the views.
    func load() async {
        data = await library.read()
        accounts = await accountStore.all()
        matgateLibraries = await accountStore.libraries(of: accounts.map(\.id))
        if !started && (!data.connections.isEmpty || accounts.contains(where: \.isSignedIn)) {
            markStarted()
        }
    }

    /// "Auf diesem Gerät loslegen": an empty library, no account.
    func startLocal() {
        markStarted()
    }

    private func markStarted() {
        started = true
        if !temporary {
            AppGroup.defaults.set(true, forKey: "started")
        }
    }

    // MARK: - the own library

    /// Saves a connection; the password goes into the keychain only with "Im Schlüsselbund speichern" (off: a saved one is forgotten). An SSH key
    /// (`key`): `.set` keeps the text of the file in the keychain, `.remove` forgets it and its passphrase.
    @discardableResult
    func save(_ connection: RemoteConnection, password: String, keepPassword: Bool, key: KeyChange = .keep) async throws -> RemoteConnection {
        // ThixGate checks that a connection "über Matgate" names one of its accounts; a connection of ThixGate's library names ThixGate's accounts,
        // which this device does not have – MatGate keeps such fields as they are (it opens the connection directly)
        let saved = try await library.save(connection, accounts: nil)
        if keepPassword {
            if !password.isEmpty {
                vault.setPassword(password, for: saved.id)
            }
        } else {
            vault.forgetPassword(saved.id)
        }
        switch key {
        case .keep: break
        case .set(let text): vault.setPrivateKey(text, for: saved.id)
        case .remove: vault.setPrivateKey(nil, for: saved.id)
        }
        data = await library.read()
        markStarted()
        return saved
    }

    /// The pointer mode a session chose for an own connection (MatGate's field; ThixGate leaves it alone).
    func setPointerMode(_ mode: String, of id: UUID) async {
        guard var connection = data.connection(id), connection.pointerMode != mode else { return }
        connection.pointerMode = mode
        _ = try? await library.save(connection, accounts: nil)
        data = await library.read()
    }

    func delete(connection id: UUID) async {
        try? await library.delete(connection: id)
        vault.forget(id)
        data = await library.read()
    }

    func toggleFavorite(_ id: UUID) async {
        guard let connection = data.connection(id) else { return }
        try? await library.setFavorite(id, !connection.isFavorite)
        data = await library.read()
    }

    @discardableResult
    func save(folder: RemoteFolder) async throws -> RemoteFolder {
        let saved = try await library.save(folder: folder)
        data = await library.read()
        return saved
    }

    func delete(folder id: UUID) async {
        try? await library.delete(folder: id)
        data = await library.read()
    }

    // MARK: - sessions

    /// Opens a session of a connection (or shows the one that runs); `present: false` for a window of its own.
    func open(_ entry: ConnectionEntry, present: Bool = true) {
        guard let target = SessionTarget(entry) else { return }
        sessions.open(target, present: present)
        if case .local(let connection) = entry {
            Task {
                try? await library.markUsed(connection.id)
                data = await library.read()
            }
        }
    }

    // MARK: - Matgate

    /// A sign-in finished: a new account (or the same one with the new token), its library read at once. The token is kept even when `me` cannot
    /// be read right now (`MatgateAccounts.signIn`): the device is listed in Matgate from this moment.
    func signedIn(server: URL, token: String, accountName: String? = nil, version: String) async throws {
        let account = try await accountStore.signIn(server: server, token: token, accountName: accountName, version: version)
        markStarted()
        accounts = await accountStore.all()
        await refresh(account.id)
    }

    func rename(account id: UUID, to name: String) async {
        try? await accountStore.rename(id, to: name)
        accounts = await accountStore.all()
    }

    func signOut(_ id: UUID) async {
        await accountStore.signOut(id)
        await reloadAccounts()
    }

    func remove(account id: UUID) async {
        await accountStore.remove(id)
        await reloadAccounts()
    }

    private func reloadAccounts() async {
        accounts = await accountStore.all()
        matgateLibraries = await accountStore.libraries(of: accounts.map(\.id))
    }

    /// Reads the library of one Matgate (304 keeps the copy; 401 signs the account out here).
    func refresh(_ id: UUID) async {
        #if DEBUG
        // the invented Matgate of the screenshots has no server to ask
        if id == DebugHooks.demoAccountID { return }
        #endif
        guard !refreshing.contains(id) else { return }
        refreshing.insert(id)
        defer { refreshing.remove(id) }
        do {
            let fresh = try await accountStore.refresh(id)
            matgateLibraries[id] = fresh
            problems[id] = nil
        } catch MatgateError.signedOut {
            let name = accounts.first { $0.id == id }?.name ?? "Matgate"
            notice = String(localized: "“\(name)” signed this device out. Sign in again to see its connections.")
            problems[id] = nil
        } catch {
            problems[id] = error.localizedDescription
        }
        await reloadAccounts()
    }

    /// The libraries of every signed-in Matgate: at the start, on returning to the app (at most once a minute), pulled to refresh (`force`) and
    /// every 5 minutes while the app is in front.
    func refreshAll(force: Bool = false) async {
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 60 {
            return
        }

        lastRefresh = Date()
        for account in accounts where account.isSignedIn {
            await refresh(account.id)
        }
    }

    func becameActive() {
        sessions.enterForeground()
        loop?.cancel()
        loop = Task { [weak self] in
            await self?.refreshAll()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.refreshAll(force: true)
            }
        }
    }

    func wentToBackground() {
        sessions.enterBackground()
        loop?.cancel()
        loop = nil
    }
}

extension AppModel {
    /// The model of the app as it runs: the app group and the keychain – or, in DEBUG, what the tests ask for (`MATGATE_RESET`, `MATGATE_DEMO`,
    /// `MATGATE_SERVER` + `MATGATE_TOKEN`, `MATGATE_KEEP`).
    static func live() -> AppModel {
        #if DEBUG
        if let model = DebugHooks.model() {
            return model
        }
        #endif
        return AppModel(folder: AppGroup.folder, accountSecrets: AppGroup.matgateKeychain, vaultSecrets: AppGroup.vaultKeychain, temporary: false)
    }
}

/// What saving a connection does with its SSH key in the keychain.
enum KeyChange: Equatable {
    case keep
    /// The text of a key file (imported or pasted).
    case set(String)
    case remove
}
