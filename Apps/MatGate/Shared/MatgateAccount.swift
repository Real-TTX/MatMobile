import Foundation
import MatKit

/// A Matgate this device knows (ThixGate's `MatgateAccount`): checked at `/health`, signed in with the device sign-in, its library kept as a copy
/// (`matgate/<id>.json`). The token is in the keychain (`info.schmoldt.matgate.matgate`, account `<id>`), never here. `deviceId` nil = not signed in.
struct MatgateAccount: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    /// A name for people ("Matgate Büro"); never the address by default – the name shows in the lists and on screenshots.
    var name: String
    var serverUrl: String
    var userName = ""
    var displayName = ""
    var deviceId: String?
    var lastVersion = ""
    var lastChecked: Date?
    var libraryRevision = ""
    var libraryFetched: Date?

    var isSignedIn: Bool { deviceId != nil }
    var server: URL? { URL(string: serverUrl) }

    /// Matgate opens its SSH connections as a terminal for apps (`/app/api/ssh/{id}/terminal`, Matgate 0.75.0; docs/MATGATE.md › 16).
    var hasTerminals: Bool { Self.version(lastVersion, isAtLeast: [0, 75, 0]) }

    /// "0.75.0-ci.720" ≥ [0, 75, 0]: the leading numbers compared (an empty or odd version = no).
    static func version(_ version: String, isAtLeast wanted: [Int]) -> Bool {
        let numbers = version.split(whereSeparator: { !$0.isNumber && $0 != "." }).first.map {
            $0.split(separator: ".").compactMap { Int($0) }
        } ?? []
        guard !numbers.isEmpty else { return false }
        for (index, part) in wanted.enumerated() {
            let have = index < numbers.count ? numbers[index] : 0
            if have != part { return have > part }
        }
        return true
    }

    init(id: UUID = UUID(), name: String, serverUrl: String) {
        self.id = id
        self.name = name
        self.serverUrl = serverUrl
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Matgate"
        serverUrl = try c.decodeIfPresent(String.self, forKey: .serverUrl) ?? ""
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        lastVersion = try c.decodeIfPresent(String.self, forKey: .lastVersion) ?? ""
        lastChecked = try c.decodeIfPresent(Date.self, forKey: .lastChecked)
        libraryRevision = try c.decodeIfPresent(String.self, forKey: .libraryRevision) ?? ""
        libraryFetched = try c.decodeIfPresent(Date.self, forKey: .libraryFetched)
    }
}

/// The library of a Matgate account as Matgate's app API gives it (`GET /app/api/library`, ThixGate's `MatgateLibrary`): the connections the person
/// may work in, with their folders – never a password. Read-only here.
struct MatgateLibrary: Codable, Hashable, Sendable {
    var revision = ""
    var user = MatgateLibraryUser()
    var folders: [MatgateFolderItem] = []
    var connections: [MatgateConnectionItem] = []

    init(revision: String = "", user: MatgateLibraryUser = MatgateLibraryUser(), folders: [MatgateFolderItem] = [], connections: [MatgateConnectionItem] = []) {
        self.revision = revision
        self.user = user
        self.folders = folders
        self.connections = connections
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decodeIfPresent(String.self, forKey: .revision) ?? ""
        user = try c.decodeIfPresent(MatgateLibraryUser.self, forKey: .user) ?? MatgateLibraryUser()
        folders = try c.decodeIfPresent([MatgateFolderItem].self, forKey: .folders) ?? []
        connections = try c.decodeIfPresent([MatgateConnectionItem].self, forKey: .connections) ?? []
    }
}

struct MatgateLibraryUser: Codable, Hashable, Sendable {
    var id = ""
    var userName = ""
    var displayName = ""
    var canCreatePrivate = false
    var canCreateShared = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        canCreatePrivate = try c.decodeIfPresent(Bool.self, forKey: .canCreatePrivate) ?? false
        canCreateShared = try c.decodeIfPresent(Bool.self, forKey: .canCreateShared) ?? false
    }
}

/// A folder of Matgate: "Labor/Linux" (path), "Linux" (name), "Labor" (parent).
struct MatgateFolderItem: Codable, Hashable, Sendable {
    var path = ""
    var name = ""
    var parent = ""

    init(path: String, name: String = "", parent: String = "") {
        self.path = path
        self.name = name.isEmpty ? (path.split(separator: "/").last.map(String.init) ?? path) : name
        self.parent = parent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        parent = try c.decodeIfPresent(String.self, forKey: .parent) ?? ""
    }
}

/// A connection in Matgate (ThixGate's `MatgateConnectionItem`).
struct MatgateConnectionItem: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    /// "rdp", "vnc", "ssh", "sftp", "ftp", "smb", "webdav", "website", "mssql", "mysql", "postgres".
    var protocolName = ""
    var host = ""
    var port = 0
    var userName = ""
    var domain = ""
    /// The folder path ("Labor/Linux"); empty: none.
    var folder = ""
    var notes = ""
    /// What the person may do in Matgate: ReadOnly (watch only, a session on Matgate), Connect, Edit, Manage.
    var level = ""
    var canDelete = false
    /// Matgate's layout name ("de-de-qwertz").
    var keyboardLayout = ""
    var ignoreCertificate = true
    /// Matgate has a password or key for it – which stays in Matgate.
    var hasStoredLogin = false
    var credentialName = ""
    var isPrivate = false
    var url = ""
    var rootPath = ""
    var database = ""
    /// Not Matgate's: set when the tree is built – this Matgate opens its SSH connections as a terminal for the app (`hasTerminals`).
    var opensTerminal = false

    init(id: UUID = UUID(), name: String, protocolName: String, host: String, port: Int = 0, folder: String = "", level: String = "Connect",
         userName: String = "", hasStoredLogin: Bool = false) {
        self.id = id
        self.name = name
        self.protocolName = protocolName
        self.host = host
        self.port = port
        self.folder = folder
        self.level = level
        self.userName = userName
        self.hasStoredLogin = hasStoredLogin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        protocolName = try c.decodeIfPresent(String.self, forKey: .protocolName) ?? ""
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 0
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? ""
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        level = try c.decodeIfPresent(String.self, forKey: .level) ?? ""
        canDelete = try c.decodeIfPresent(Bool.self, forKey: .canDelete) ?? false
        keyboardLayout = try c.decodeIfPresent(String.self, forKey: .keyboardLayout) ?? ""
        ignoreCertificate = try c.decodeIfPresent(Bool.self, forKey: .ignoreCertificate) ?? true
        hasStoredLogin = try c.decodeIfPresent(Bool.self, forKey: .hasStoredLogin) ?? false
        credentialName = try c.decodeIfPresent(String.self, forKey: .credentialName) ?? ""
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        rootPath = try c.decodeIfPresent(String.self, forKey: .rootPath) ?? ""
        database = try c.decodeIfPresent(String.self, forKey: .database) ?? ""
    }

    enum CodingKeys: String, CodingKey {
        case id, name, protocolName = "protocol", host, port, userName, domain, folder, notes, level, canDelete, keyboardLayout, ignoreCertificate,
             hasStoredLogin, credentialName, isPrivate, url, rootPath, database
    }

    /// The protocol of Matgate's name; nil: one ThixGate does not know either (ThixGate's `ProtocolKind`).
    var protocolKind: RemoteProtocol? {
        let known = ["rdp", "vnc", "ssh", "sftp", "ftp", "smb", "webdav", "website", "mssql", "mysql", "postgres"]
        return known.contains(protocolName.lowercased()) ? RemoteProtocol(matgateName: protocolName) : nil
    }

    /// Only to watch: opens as a session on Matgate, which passes no key and no pointer on.
    var isWatchOnly: Bool { level == "ReadOnly" }
}

/// The Matgate accounts of this device (`accounts.json`), their tokens (keychain) and the copies of their libraries (`matgate/<id>.json`, the bytes as
/// Matgate sent them). A 401 anywhere signs the account out here: the token and the copy go, the account stays (to sign in again).
actor MatgateAccounts {
    let folder: URL
    let secrets: SecretStore
    let session: URLSession
    private var accounts: [MatgateAccount]
    private var libraries: [UUID: MatgateLibrary] = [:]

    init(folder: URL, secrets: SecretStore, session: URLSession = MatgateAPI.session) {
        self.folder = folder
        self.secrets = secrets
        self.session = session
        let file = folder.appendingPathComponent("accounts.json")
        accounts = (try? Self.decoder.decode([MatgateAccount].self, from: Data(contentsOf: file))) ?? []
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func all() -> [MatgateAccount] {
        accounts
    }

    func account(_ id: UUID) -> MatgateAccount? {
        accounts.first { $0.id == id }
    }

    func token(_ id: UUID) -> String? {
        secrets.read(id.uuidString.lowercased())
    }

    func api(_ id: UUID) -> MatgateAPI? {
        guard let account = account(id), let server = account.server else { return nil }
        return MatgateAPI(server: server, token: token(id), session: session)
    }

    /// The copy of the account's library; nil before the first read.
    func library(_ id: UUID) -> MatgateLibrary? {
        if let library = libraries[id] {
            return library
        }

        guard let data = try? Data(contentsOf: libraryFile(id)), let library = try? JSONDecoder().decode(MatgateLibrary.self, from: data) else {
            return nil
        }

        libraries[id] = library
        return library
    }

    func libraries(of ids: [UUID]) -> [UUID: MatgateLibrary] {
        var result: [UUID: MatgateLibrary] = [:]
        for id in ids {
            result[id] = library(id)
        }
        return result
    }

    /// A sign-in: a new account, or the one of the same server and person gets the new token.
    @discardableResult
    func signedIn(server: URL, token: String, me: MatgateMe, version: String, name: String? = nil, id: UUID? = nil) throws -> MatgateAccount {
        let address = server.absoluteString
        // the person unknown (`signIn` could not read `me`): the one signed-out account of this server is the one signed in again – a display
        // name is no user name to match by; else a new account (never another person's token put into an account)
        let known = !me.user.userName.isEmpty
        let ofServer = accounts.filter { $0.serverUrl == address }
        let signedOut = ofServer.filter { !$0.isSignedIn }
        var account = accounts.first { $0.id == id }
            ?? (known ? ofServer.first { $0.userName.isEmpty || $0.userName == me.user.userName } : (signedOut.count == 1 ? signedOut.first : nil))
            ?? MatgateAccount(id: id ?? UUID(), name: name ?? suggestedName(), serverUrl: address)
        if let name, !name.isEmpty { account.name = name }
        if known {
            account.userName = me.user.userName
        }
        if known || !me.user.displayName.isEmpty {
            account.displayName = me.user.displayName
        }
        account.deviceId = me.deviceId ?? "device"
        account.lastVersion = version
        account.lastChecked = Date()
        let key = account.id.uuidString.lowercased()
        let previous = secrets.read(key)
        secrets.write(token, account: key)
        do {
            try put(account)
        } catch {
            // not saved: the keychain as it was (`signIn` signs the new token out at Matgate)
            if let previous { secrets.write(previous, account: key) } else { secrets.delete(key) }
            throw error
        }
        return account
    }

    /// The end of a device sign-in: Matgate just gave `token`, so the device is listed there now – the app must not lose the token, else the device
    /// stays in Matgate with nobody holding it. `me` is read (tried again after 1 and 2 s); when it still cannot be read (no network for a moment, a
    /// 5xx, the sign-in sheet closed meanwhile) the account is kept all the same with what the sign-in said (`accountName`, Matgate's display name) – the
    /// next read of the library fills in the person (`refresh`). Only a 401 (the token is not valid after all) keeps nothing. Should the account not be saved, the
    /// token is signed out at Matgate (best effort), so no device is left behind.
    @discardableResult
    func signIn(server: URL, token: String, accountName: String?, version: String,
                retryDelays: [UInt64] = [1_000_000_000, 2_000_000_000]) async throws -> MatgateAccount {
        let api = MatgateAPI(server: server, token: token, session: session)
        var me: MatgateMe?
        var attempt = 0
        while me == nil {
            do {
                me = try await api.me()
            } catch MatgateError.signedOut {
                throw MatgateError.signedOut
            } catch {
                guard attempt < retryDelays.count, !Task.isCancelled else { break }
                try? await Task.sleep(nanoseconds: retryDelays[attempt])
                attempt += 1
            }
        }

        // Matgate's `accountName` is the display name (the user name only without one): shown, never taken as the user name – the person stays
        // unknown until the library names them
        let person = me ?? MatgateMe(user: MatgateMe.User(id: "", userName: "", displayName: accountName ?? ""), deviceId: nil, deviceName: nil, version: nil)
        do {
            return try signedIn(server: server, token: token, me: person, version: me?.version ?? version)
        } catch {
            try? await api.logout()
            throw error
        }
    }

    /// "Matgate", "Matgate 2", … – never the address.
    func suggestedName() -> String {
        let names = Set(accounts.map(\.name))
        guard names.contains("Matgate") else { return "Matgate" }
        var number = 2
        while names.contains("Matgate \(number)") { number += 1 }
        return "Matgate \(number)"
    }

    func rename(_ id: UUID, to name: String) throws {
        guard var account = account(id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        account.name = trimmed.isEmpty ? account.name : String(trimmed.prefix(LibraryRules.maxNameLength))
        try put(account)
    }

    /// Reads the library from Matgate (only what changed travels: If-None-Match with the revision of the copy). 401: signed out here.
    @discardableResult
    func refresh(_ id: UUID) async throws -> MatgateLibrary {
        guard var account = account(id), let server = account.server else {
            throw MatgateError.signedOut
        }
        guard let token = token(id) else {
            forgetSignIn(id)
            throw MatgateError.signedOut
        }

        let api = MatgateAPI(server: server, token: token, session: session)
        // as ThixGate's RefreshLibraryAsync (CheckAsync first): the address is asked at /health – the token goes only to a Matgate (an address
        // that answers as something else now gets no token: `.notMatgate`), one that cannot be reached is not asked further (`.unreachable`) –
        // and its version is noted
        let health = try await api.health()
        let cached = library(id)
        let answer: MatgateLibraryAnswer
        do {
            answer = try await api.library(revision: cached?.revision)
        } catch MatgateError.signedOut {
            forgetSignIn(id)
            throw MatgateError.signedOut
        }

        // the actor was free while Matgate answered: the person may have signed out or removed the account meanwhile (or signed in again with
        // another token) – then this answer is not kept, and the account is neither brought back nor marked signed in again
        guard let current = self.account(id), current.isSignedIn, self.token(id) == token else {
            throw MatgateError.signedOut
        }
        account = current

        let library: MatgateLibrary
        switch answer {
        case .notModified:
            // ThixGate's: a 304 without a copy is no library (the copy was asked for with its revision, so there was one)
            guard let kept = cached else {
                throw MatgateError.server(status: 304, message: String(localized: "Matgate sent a library the app cannot read."))
            }
            library = kept
        case .changed(let fresh, let bytes):
            library = fresh
            try FileManager.default.createDirectory(at: libraryFile(id).deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: libraryFile(id), options: [.atomic])
            libraries[id] = fresh
        }

        account.libraryRevision = library.revision
        account.libraryFetched = Date()
        account.lastChecked = Date()
        if let version = health.version, !version.isEmpty {
            account.lastVersion = version
        }
        if !library.user.userName.isEmpty {
            account.userName = library.user.userName
            account.displayName = library.user.displayName
        }
        try put(account)
        return library
    }

    /// Signs this device out: tells Matgate (best effort – not reachable, the device stays listed there until it is removed) and forgets token and
    /// library here.
    func signOut(_ id: UUID) async {
        if let api = api(id), api.token != nil {
            try? await api.logout()
        }
        forgetSignIn(id)
    }

    /// Signs out and forgets the account.
    func remove(_ id: UUID) async {
        await signOut(id)
        accounts.removeAll { $0.id == id }
        try? save()
    }

    /// The token and the copy go (a 401, a sign-out); the account stays to sign in again.
    func forgetSignIn(_ id: UUID) {
        secrets.delete(id.uuidString.lowercased())
        libraries[id] = nil
        try? FileManager.default.removeItem(at: libraryFile(id))
        if let index = accounts.firstIndex(where: { $0.id == id }) {
            accounts[index].deviceId = nil
            accounts[index].libraryRevision = ""
            accounts[index].libraryFetched = nil
            try? save()
        }
    }

    /// The demo of the screenshots: an account with its library, no token.
    func seed(_ account: MatgateAccount, library: MatgateLibrary) throws {
        try put(account)
        let data = try Self.encoder.encode(library)
        try FileManager.default.createDirectory(at: libraryFile(account.id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: libraryFile(account.id), options: [.atomic])
        libraries[account.id] = library
    }

    /// Into the list and the file – or neither (a file that could not be written leaves the list as it was).
    private func put(_ account: MatgateAccount) throws {
        let before = accounts
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        do {
            try save()
        } catch {
            accounts = before
            throw error
        }
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder.encode(accounts).write(to: folder.appendingPathComponent("accounts.json"), options: [.atomic])
    }

    private func libraryFile(_ id: UUID) -> URL {
        folder.appendingPathComponent("matgate", isDirectory: true).appendingPathComponent(id.uuidString.lowercased() + ".json")
    }
}
